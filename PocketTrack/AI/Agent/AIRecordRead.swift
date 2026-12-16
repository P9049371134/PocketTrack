import Foundation

/// Narrow read-only requests that do not need a conversation or a model-generated filter.
nonisolated enum AIRecordRead {
    case categories(archived: Bool?, unused: Bool, countOnly: Bool)
    case friends(owedToMe: Bool?)
    case budgets(month: String, chart: Bool)

    static func resolve(_ text: String, now: Date) -> Self? {
        let lower = text.lowercased()
        func matches(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        guard !matches(#"\b(add|edit|set|create|archive|remove|delete|update|change|record|draft|plan|compare|why|recommend|explain|transactions?|forecast|analy\w*|should)\b"#) else { return nil }
        if matches(#"\bcategories\b"#), !matches(#"\b(income|expens\w*|spen\w*|budget\w*|friends?|chart|breakdown|above|over|under)\b"#),
           matches(#"\b(list|show|stored|unused|archived|active|how many|inventory|count)\b"#),
           case .none = FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: now) {
            return .categories(archived: lower.contains("archived") ? true : lower.contains("active") ? false : nil,
                               unused: lower.contains("unused"), countOnly: matches(#"how many|count"#))
        }
        if matches(#"^(?:(?:please )?(?:list|show|check|get) (?:me )?(?:all )?(?:my )?(?:friends?|friend balances|friend ledger|friend debts)|who owes me|who do i owe)[?.! ]*$"#) {
            return .friends(owedToMe: lower.contains("owes me") ? true : lower.contains("i owe") ? false : nil)
        }
        if matches(#"\bbudgets?\b"#), matches(#"\b(show|list|check|usage|status|remaining|left|progress|chart|limits?)\b"#),
           !matches(#"\b(income|spend\w*|categor\w*|friends?|and|except|only|next|since|from|between)\b"#) {
            let month: Date
            switch FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: now) {
            case .resolved(let range, _):
                guard range.dayCount >= 28, Calendar.current.isDate(range.start, equalTo: range.displayEnd, toGranularity: .month) else { return nil }
                month = range.start
            case .none:
                guard !matches(#"\b(last|past|previous|year|20\d\d)\b"#) else { return nil }
                month = now
            case .ambiguous: return nil
            }
            let allowed = lower.replacingOccurrences(of: #"\b(show|list|check|my|the|all|me|how|much|is|in|for|this|last|month|monthly|budgets?|usage|status|remaining|left|progress|chart|limits?|please|january|february|march|april|may|june|july|august|september|october|november|december|20\d\d(-\d\d)?)\b"#, with: "", options: .regularExpression)
            guard !allowed.contains(where: { $0.isLetter || $0.isNumber }) else { return nil }
            return .budgets(month: String(FinancialQueryService.isoDayString(month).prefix(7)), chart: lower.contains("chart"))
        }
        return nil
    }

    var query: AIToolCallPayload {
        switch self {
        case .categories: .init(name: "query_category_inventory", arguments: [:])
        case .friends: .init(name: "query_friends", arguments: [:])
        case .budgets(let month, _): .init(name: "query_financial_summary", arguments: ["month_yyyy_mm": .string(month)])
        }
    }

    func response(_ output: AIToolExecutionOutput) -> AIChatMessage {
        let failure = AIChatMessage(role: .assistant, content: "I couldn’t verify these records.")
        guard output.toolRecord.succeeded else { return failure }
        let data = Data(output.responseJSONForLLM.utf8)
        var charts: [AIChartSpec] = []
        let text: String
        switch self {
        case .categories(let archived, let unused, let countOnly):
            guard let result = try? JSONDecoder().decode(AICategoryInventoryResult.self, from: data) else { return failure }
            let items = result.items.filter { (archived == nil || $0.isArchived == archived) && (!unused || $0.transactionCount == 0) }
            text = "\(items.count) categories" + (countOnly || items.isEmpty ? "." : " · " + items.map(\.name).joined(separator: ", "))
        case .friends(let direction):
            guard let items = try? JSONDecoder().decode([AIFriendBalanceItem].self, from: data) else { return failure }
            let lines = items.filter { direction == nil || (direction == true ? $0.netBalance > 0 : $0.netBalance < 0) }.map {
                $0.netBalance > 0 ? "\($0.name) owes you \($0.formattedAmount)" :
                    $0.netBalance < 0 ? "You owe \($0.name) \($0.formattedAmount)" : "\($0.name) · Settled"
            }
            text = lines.isEmpty ? "No matching friend balances." : lines.joined(separator: "\n")
        case .budgets(let month, let chart):
            guard let snap = output.snapshotResult, snap.budgetPeriodMonthISO == month else { return failure }
            if chart && !snap.budgetStatuses.isEmpty { charts = [AIChartService.buildBudgetProgressChart(from: snap)] }
            text = snap.budgetStatuses.isEmpty ? "No budgets for \(snap.periodLabel)." :
                ([snap.periodLabel] + snap.budgetStatuses.map {
                    "\($0.title) · \(INRFormatter.string(from: $0.spent)) of \(INRFormatter.string(from: $0.limit)) spent"
                }).joined(separator: "\n")
        }
        return AIChatMessage(role: .assistant, content: text, toolCalls: [output.toolRecord],
            charts: charts, diagnosticsSummary: "Native lookup • 0 inference passes", usedFinancialData: true)
    }
}
