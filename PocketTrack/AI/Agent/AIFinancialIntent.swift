import Foundation
import SwiftData

/// A single personal ledger window. Comparisons, forecasts and mutations have separate tools.
@MainActor
struct AIFinancialIntent {
    enum Operation { case summary, count, history, analysis }
    enum ResolutionError: Error { case clarify(String) }

    let operation: Operation
    let scope: AIFinancialQueryScope
    let metrics: [AIRequestedMetric]
    let chart: AIChartKind?
    let completeBreakdown: Bool
    let contextual: Bool
    let answerNatively: Bool

    static func resolve(_ text: String, conversation: AIConversation, context: ModelContext,
                        referenceDate: Date, list: Bool) throws -> Self? {
        let lower = text.lowercased().replacingOccurrences(of: "current month", with: "this month")
            .replacingOccurrences(of: "previous month", with: "last month")
        func matches(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        let metrics = AIRequestRouter.detectRequestedMetrics(in: lower)
        guard !matches(#"\b(compar\w*|versus|vs|trend\w*|forecast\w*|predict\w*|plan\w*|assume|hypothetical|add|record|log|edit|delete|create|update|draft|budget\w*|friend\w*|owes?|lent|borrowed|inventory|archived|unused|stored categories|how many categories)\b"#) else { return nil }

        let follow = matches(#"\b(same (?:category|filters?|period|data|scope)|that category|those transactions|of that|for those|break (?:that|it) down|chart (?:it|that))\b|^(?:what about|how about|and) (?:last|this|today|yesterday|cash|upi)\b"#)
        let previous = conversation.messages.last(where: { $0.role == .assistant })?.verifiedScope
        let prior = follow && !matches(#"same period|overall|all categories"#) ? previous : nil
        let breakdown = metrics.contains(.categoryBreakdown) || matches(#"break.?down|category.wise|break .* down"#)
        let wantsChart = matches(#"\b(chart|graph|plot|donut|doughnut|pie|visuali[sz]e)\b"#)
        let summary = matches(#"\b(summary|summari[sz]e|overview|cash ?flow|monthly report)\b"#)
        var date = FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: referenceDate)
        // A range must not silently collapse to the first recognized day.
        for separator in [" through ", " to ", " – ", " until ", " and "] {
            guard let split = lower.range(of: separator),
                  case .resolved(let start, _) = FinancialQueryService.resolveNaturalDateExpression(
                    in: String(lower[..<split.lowerBound]), referenceDate: referenceDate),
                  case .resolved(let end, _) = FinancialQueryService.resolveNaturalDateExpression(
                    in: String(lower[split.upperBound...]), referenceDate: referenceDate) else { continue }
            guard start.start <= end.displayEnd, separator != " and " || lower.contains("between") else { return nil }
            date = .resolved(LedgerCalculator.dateRange(for: .custom, anchorDate: referenceDate,
                customStart: start.start, customEnd: end.displayEnd), preset: .custom)
            break
        }
        let range: DateRangeWindow
        switch date {
        case .resolved(let window, _): range = window
        case .ambiguous(let reason): throw ResolutionError.clarify(reason)
        case .none:
            if matches(#"\b(?:days|weeks|quarter|last|previous|prior|past|since)\b"#) && !matches(#"\b(?:trend|analy\w*|recurring|anomal\w*|months)\b"#) {
                throw ResolutionError.clarify("Which start and end dates should I use?")
            }
            guard !matches(#"\b(last|past|previous|since|between|from|quarter|annual|20\d\d|months|weeks|days|january|february|march|april|june|july|august|september|october|november|december)\b"#) else { return nil }
            if follow, let previous {
                range = FinancialQueryService.resolveDateRange(preset: .custom, customStartISO: previous.startISO,
                    customEndISO: previous.endISO, referenceDate: referenceDate)
            } else {
                guard !matches(#"\b(overview|all information|all data|all records|everything|history)\b"#) || lower.contains("monthly") else { return nil }
                range = FinancialQueryService.resolveDateRange(preset: .thisMonth, referenceDate: referenceDate)
            }
        }
        guard follow || summary || list || !metrics.isEmpty || matches(#"transaction|expenditure|upi|kharch"#) else { return nil }
        let analysis = matches(#"\b(why|explain|analy[sz]\w*|advice|suggest\w*|recommend\w*|largest|smallest|average|top|highest|lowest|recurring|anomal\w*|save|should|if|how can|daily|weekly|median|percentage|percent|ratio|patterns?|impact)\b"#)
        let count = matches(#"\b(how many|count|number of)\b"#) && matches(#"\b(transactions?|payments?|purchases?|expenses?|entries|times)\b"#)
        let history = !count && (list && !summary && !wantsChart && !breakdown) || matches(#"\b(list|history|each transaction|every transaction|show transactions)\b"#)
        let income = metrics.contains(.income)
        let spending = metrics.contains(.expenses) || lower.contains("expenditure")
        let both = (income && spending) || metrics.contains(.netCashflow) || lower.contains("overview")
        let type: TransactionType? = both ? nil : income ? .income : spending ? .expense :
            prior?.transactionTypeFilter.flatMap(TransactionType.init(rawValue:))

        func capture(_ pattern: String) -> String? {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let r = Range(match.range(at: 1), in: lower) else { return nil }
            return String(lower[r])
        }
        let keyword = capture(#"(?:keyword|containing|matching|mentioning|note(?:d)?(?: contains)?)\s*[:=]?\s*["“]([^"”]+)["”]"#)
            ?? capture(#"(?:keyword|containing|matching|mentioning|note(?:d)?(?: contains)?)\s*[:=]?\s*([\w-]+)"#)
        let categoryText = keyword.map { lower.replacingOccurrences(of: $0, with: "") } ?? lower
        let cash = categoryText.range(of: #"\bcash\b(?![ -]flow)"#, options: .regularExpression) != nil
        let upi = categoryText.range(of: #"\bupi\b"#, options: .regularExpression) != nil
        let payment = cash && upi ? nil : cash ? PaymentMethod.cash.rawValue : upi ? PaymentMethod.upi.rawValue : prior?.paymentMethodFilter
        let stored = try context.fetch(FetchDescriptor<Category>())
        let names = stored.map(\.name) + ["Uncategorized"]
        let normalized = categoryText.replacingOccurrences(of: " and ", with: " & ")
        let hits = names.filter { name in
            let key = name.lowercased()
            let generic = ["income","expense","expenses","spending","all","cash","upi","transactions","summary",
                           "category","chart","breakdown","financial","month","this month","cash flow","overview","total"]
            guard !generic.contains(key) else { return false }
            if key == "other" && matches(#"other (?:categories|expenses|transactions|spending)"#) { return false }
            let alias = key.components(separatedBy: " & ").first ?? key
            return [key, alias].contains { term in
                !term.isEmpty && normalized.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: term) + #"\b"#, options: .regularExpression) != nil
            }
        }
        guard hits.count <= 1, !matches(#"\b(except|excluding|without|exclude)\b"#) else {
            throw ResolutionError.clarify("Please specify one category or ask for all categories.")
        }
        if hits.isEmpty && matches(#"\b(?:category named|category called|category filter|category:|only for)\s+"#) {
            throw ResolutionError.clarify("Which stored category should I use?")
        }
        let category = hits.first ?? (matches(#"all categories|overall"#) ? nil : prior?.categoryFilter)
        let amount = #"\s*(?:₹|rs\.?|inr)?\s*([0-9][0-9,]*(?:\.[0-9]+)?)"#
        func bound(_ prefix: String) -> Decimal? {
            capture(prefix + amount).flatMap { Decimal(string: $0.replacingOccurrences(of: ",", with: "")) }
        }
        let between = matches(#"between\s+(?:20\d\d-|\d+/|\d+ [a-z]{3,9} 20\d\d)"#) ? nil : bound(#"\bbetween"#)
        let minimum = between ?? bound(#"\b(?:at least|minimum)"#) ?? bound(#"\b(?:above|over(?!\s+\d+\s+(?:days|weeks|months))|more than|greater than)"#).map { $0 + Decimal(1)/100 }
        let maximum = (between != nil ? bound(#"\band"#) : nil) ?? bound(#"\b(?:at most|maximum|up to)"#) ?? bound(#"\b(?:below|under|less than)"#).map { $0 - Decimal(1)/100 }
        if [minimum, maximum].compactMap({ $0 }).contains(where: { AnyCodableValue.string(String(describing: $0)).decimalValue == nil }) {
            throw ResolutionError.clarify("Please give a positive amount with at most two decimal places.")
        }
        if let minimum, let maximum, minimum > maximum {
            throw ResolutionError.clarify("Please give a valid amount range.")
        }
        let includeZeros = matches(#"\b(zero|no spending|no expenses|unspent|no transactions|₹0)\b"#) && breakdown
        let scope = AIFinancialQueryScope(
            startISO: FinancialQueryService.isoDayString(range.start), endISO: FinancialQueryService.isoDayString(range.displayEnd),
            periodLabel: range.title, calendarIdentifier: String(describing: Calendar.current.identifier),
            timezoneIdentifier: Calendar.current.timeZone.identifier, dataRevision: "",
            transactionTypeFilter: type?.rawValue, categoryFilter: category, paymentMethodFilter: payment,
            searchKeyword: keyword ?? prior?.searchKeyword, isPersonalScope: true,
            minAmount: minimum ?? prior?.minAmount, maxAmount: maximum ?? prior?.maxAmount, includeZeroCategories: includeZeros,
            categoryID: stored.first(where: { $0.name == category })?.id)
        let kind: AIChartKind? = wantsChart ? (matches(#"donut|doughnut|pie|circular"#) ? .donut : .bar) : nil
        let aggregate = count || (!history && matches(#"total transactions?|transaction totals?"#)) || (!breakdown && !wantsChart && (income || spending)) || both
            || (summary && (wantsChart || !matches(#"and (?:all|every) categor"#)))
            || (wantsChart && breakdown) || lower.contains("breakdown") || includeZeros
        let direct = !analysis && !history && !matches(#"\b(line|area|figures only|only the|just the)\b"#)
            && (aggregate
                || category != nil || payment != nil || keyword != nil || minimum != nil || maximum != nil || prior != nil)
        return Self(operation: history ? .history : analysis ? .analysis : count ? .count : .summary, scope: scope,
                    metrics: metrics, chart: kind, completeBreakdown: breakdown || wantsChart,
                    contextual: prior != nil, answerNatively: direct)
    }

    /// Replace scope arguments before signature, cache lookup or execution.
    func validated(_ proposal: AIToolCallPayload) -> AIToolCallPayload {
        let isChart = proposal.name == "generate_chart"
        guard isChart || ["query_financial_summary","get_financial_overview"].contains(proposal.name) else { return proposal }
        var args = proposal.arguments.filter { operation != .summary && ["limit","offset","sort_by_largest"].contains($0.key) }
        if scope.includeZeroCategories == true { args["include_zero_categories"] = .bool(true) }
        args["period"] = .string("custom")
        args["start_iso"] = .string(scope.startISO)
        args["end_iso"] = .string(scope.endISO)
        args["category"] = scope.categoryFilter.map(AnyCodableValue.string)
        args["payment_method"] = scope.paymentMethodFilter.map(AnyCodableValue.string)
        args["transaction_type"] = scope.transactionTypeFilter.map(AnyCodableValue.string)
        args["keyword"] = scope.searchKeyword.map(AnyCodableValue.string)
        args["min_amount"] = scope.minAmount.map { .string(String(describing: $0)) }
        args["max_amount"] = scope.maxAmount.map { .string(String(describing: $0)) }
        if isChart {
            args["chart_kind"] = .string("category_breakdown")
            args["style"] = .string((chart ?? .bar).rawValue)
        }
        return AIToolCallPayload(name: isChart ? "generate_chart" : "query_financial_summary", arguments: args)
    }
}

extension AIFinancialIntent {
    /// Never expand a failed read into a zero snapshot. Only inconsistent successful
    /// reads are retried, with the original validated arguments and no cache.
    func answer(read: (AIToolCallPayload) throws -> AIToolExecutionOutput, attempts: Int = 2) rethrows -> AIChatMessage {
        let query = validated(AIToolCallPayload(name: "query_financial_summary", arguments: [:]))
        var records: [AIToolCallRecord] = []
        for _ in 0..<attempts {
            let output = try read(query)
            records.append(output.toolRecord)
            guard output.toolRecord.succeeded, let snapshot = output.snapshotResult else { break }
            guard AIResponseValidator.consistent(snapshot, with: scope) else { continue }
            guard let card = output.summaryCard, card.sourceResultID == snapshot.resultID else { continue }
            let spec = chart.map { AIChartService.buildCategoryBreakdownChart(from: snapshot, preferredKind: $0) }
            if let spec, !AIResponseValidator.coversExpenses(spec, from: snapshot) { continue }
            let filters = [scope.categoryFilter, scope.paymentMethodFilter?.uppercased(), scope.transactionTypeFilter,
                           scope.searchKeyword, scope.minAmount.map { "≥ ₹\($0)" }, scope.maxAmount.map { "≤ ₹\($0)" }]
                .compactMap { $0 }
            let title = ([snapshot.periodLabel] + filters).joined(separator: " · ")
            let visibleMetrics = card.metrics.prefix(3).filter {
                if scope.transactionTypeFilter == "expense" { return $0.label == "Personal Expenses" }
                if scope.transactionTypeFilter == "income" { return $0.label == "Personal Income" }
                return true
            }
            var lines = [title, visibleMetrics.map { "\($0.label) \($0.valueText)" }.joined(separator: " · ")]
            if operation == .count {
                lines = [title, "\(snapshot.matchingTransactionsCount) matching transactions"]
            }
            if completeBreakdown {
                lines += snapshot.categoryBreakdown.map { "\($0.name): \(INRFormatter.string(from: $0.totalSpent))" }
            }
            let displayedCard: AIFinancialSummaryCardData
            if operation == .count {
                displayedCard = .init(sourceResultID: snapshot.resultID, title: "Matching transactions",
                    periodLabel: snapshot.periodLabel, metrics: [.init(label: "Count", valueText: String(snapshot.matchingTransactionsCount))],
                    footnote: filters.joined(separator: " · "))
            } else if scope.transactionTypeFilter != nil {
                displayedCard = .init(sourceResultID: snapshot.resultID, title: scope.categoryFilter ?? "Personal transactions",
                    periodLabel: snapshot.periodLabel, metrics: visibleMetrics, footnote: "\(snapshot.matchingTransactionsCount) matching transactions")
            } else { displayedCard = card }
            var message = AIChatMessage(role: .assistant, content: lines.joined(separator: "\n"),
                toolCalls: records, summaryCards: [displayedCard], charts: spec.map { [$0] } ?? [],
                diagnosticsSummary: "Native financial summary • 0 inference passes", usedFinancialData: true)
            message.verifiedScope = snapshot.queryScope
            return message
        }
        return AIChatMessage(role: .assistant, content: "I couldn’t verify the requested records. Please try again.",
                             toolCalls: records.filter { !$0.succeeded })
    }
}
