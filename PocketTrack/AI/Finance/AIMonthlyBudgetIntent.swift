import Foundation

/// User constraints only. Recorded cashflow stays in the separate baseline snapshot.
nonisolated struct AIMonthlyBudgetIntent: Codable, Equatable, Sendable {
    let monthISO: String
    let assumptions: AIPlanningAssumptions
    let spendingCap: Decimal?
    let monthlySaving: Decimal?
    var duration: Int { 1 }

    static func requested(_ text: String, prior: Self?) -> Bool {
        let lower = text.lowercased()
        func has(_ pattern: String) -> Bool { lower.range(of: pattern, options: .regularExpression) != nil }
        guard !has(#"\b(weeks|months|years|emergency fund|debt|afford|purchase|compare|forecast|transaction|delete|log|record|transfer)\b|\b(set|create|update|edit) (?:a |my )?(?:monthly )?budget\b"#) else { return false }
        if has(#"^(?:what is|explain|define|how does)\b"#) && !has(#"\b(my|me)\b"#) { return false }
        if has(#"^what (?:is|are) (?:a|the) "#) && !has(#"\bmy\b"#) { return false }
        let planning = has(#"\b(plan(?:ning)?|allocat\w*|budgeting|propose|suggest|divide|split|make (?:me )?a budget)\b"#)
        let subject = has(#"\b(spend\w*|budget\w*|expenses?|allowance|monthly|next month|this month)\b"#)
        if has(#"\b(savings? plan|save for|savings? goal)\b"#) && !has(#"\b(budget|spend|spending)\b"#) { return false }
        let follow = prior != nil && has(#"\b(income|allowance|budget|cap|limit|save|savings|expenses|instead|change|revise)\b"#) && has(#"\d"#)
            && !has(#"\b(spent|recorded|history|how much|show|actual)\b"#)
        return (planning && subject) || follow ||
            (has(#"\b(income|allowance)\b"#) && has(#"\b(spend|spending cap|spending limit)\b"#) && has(#"\b(save|savings)\b"#))
    }

    static func userAmounts(_ lower: String) -> AIPlanningAssumptions {
        var patch = AIContextBuilder.extractNLPlanningAssumptions(from: lower)
        patch.assumedMonthlyIncome = amount(#"income|salary|allowance|earn|receive|get paid"#, in: lower) ?? patch.assumedMonthlyIncome
        patch.expectedMonthlyExpenses = amount(#"expected (?:monthly )?(?:expenses?|spending)|expect to spend|(?<!additional )(?<!extra )monthly expenses|(?<!additional )(?<!extra )(?<!monthly )(?<!planned )(?<!maximum )expenses"#, in: lower) ?? patch.expectedMonthlyExpenses
        patch.additionalMonthlyExpense = amount(#"extra|additional (?:monthly )?expenses?|extra expenses?"#, in: lower)
        patch.currentSavingsAvailable = amount(#"already saved|existing savings|current savings|savings available"#, in: lower)
        return patch
    }

    static func amount(_ label: String, in lower: String) -> Decimal? {
        let pattern = #"\b(?:"# + label + #")\b\s*(?:(?:is|are|of|about|around|roughly|to|at|up to|under|no more than|will be|limit|cap|target|=|:)\s*)*(?:₹|rs\.?|inr)?\s*([0-9][0-9,]*(?:\.[0-9]+)?)(?![\d.]*\d)"#
        let preceding = #"(?:^|[\s₹])([0-9][0-9,]*(?:\.[0-9]+)?)\s+(?:monthly\s+)?(?:"# + label + #")\b"#
        for candidate in [pattern, preceding] {
            guard let regex = try? NSRegularExpression(pattern: candidate),
                  let m = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
                  let range = Range(m.range(at: 1), in: lower) else { continue }
            return AnyCodableValue.string(String(lower[range]).replacingOccurrences(of: ",", with: "")).planningAmount
        }
        return nil
    }

    static func resolve(_ text: String, prior: Self?, memory: AIPlanningAssumptions,
                        now: Date, calendar: Calendar = .current) -> Self {
        let lower = text.lowercased()
        let next = calendar.date(byAdding: .month, value: 1, to: now) ?? now
        let anchor = lower.contains("next month") ? next : now
        var month = String(FinancialQueryService.isoDayString(anchor, calendar: calendar).prefix(7))
        if !lower.contains("next month") && !lower.contains("this month"), let prior { month = prior.monthISO }
        if let r = lower.range(of: #"\b20\d\d-(?:0[1-9]|1[0-2])\b"#, options: .regularExpression) {
            month = String(lower[r])
        } else {
            let names = ["january","february","march","april","may","june","july","august","september","october","november","december"]
            for (i, name) in names.enumerated() {
                guard let match = lower.range(of: #"\b(?:"# + name + "|" + String(name.prefix(3)) + #")(?:\s+20\d\d)?\b"#, options: .regularExpression) else { continue }
                let year = Int(lower[match].suffix(4)) ?? (calendar.component(.year, from: now) + (i+1 < calendar.component(.month, from: now) ? 1 : 0))
                month = String(format: "%04d-%02d", year, i+1)
                break
            }
        }
        var patch = userAmounts(lower)
        let budget = amount("budget", in: lower)
        let allowance = lower.range(of: #"\b(give|gives|given|get|receive|provides?)\b"#, options: .regularExpression) != nil
        if allowance && patch.assumedMonthlyIncome == nil { patch.assumedMonthlyIncome = budget }
        let cap = amount(#"spending limit|spending cap|cap|limit|(?<!expect to )spend|maximum expenses|planned expenses"#, in: lower)
            ?? (allowance ? nil : budget) ?? prior?.spendingCap
        let saving = amount(#"save|put aside|set aside|savings? target|monthly savings?|savings? goal|(?<!existing )(?<!current )savings(?! available)"#, in: lower) ?? prior?.monthlySaving
        return Self(monthISO: month, assumptions: (prior?.assumptions ?? memory).applyingPatch(patch),
                    spendingCap: cap, monthlySaving: saving)
    }
}

nonisolated struct AIMonthlyAllocation: Codable, Equatable, Sendable {
    let category: String
    let amount: Decimal
}

extension FinancialPlanningService {
    static func monthlyBudget(_ intent: AIMonthlyBudgetIntent, baseline: AIFinancialSnapshotQueryResult,
                              record: AIToolCallRecord, now: Date) -> AIChatMessage {
        func money(_ value: Decimal) -> String { INRFormatter.string(from: value) }
        let month = FinancialQueryService.parseYearMonth(intent.monthISO)?.formatted(.dateTime.month(.wide).year()) ?? intent.monthISO
        let income = intent.assumptions.assumedMonthlyIncome
        let extra = intent.assumptions.additionalMonthlyExpense ?? 0
        let target = intent.monthlySaving ?? 0
        let expected = intent.assumptions.expectedMonthlyExpenses.map { $0 + extra }
        let observed = baseline.totalExpenses
        let history = "Recorded spending for \(baseline.periodLabel) was \(money(observed))."
        func reply(_ text: String, plan: AIPlanGoal? = nil) -> AIChatMessage {
            var message = AIChatMessage(role: .assistant, content: text, toolCalls: [record],
                plans: plan.map { [$0] } ?? [], diagnosticsSummary: "Native monthly planning • 0 inference passes",
                usedFinancialData: true)
            message.monthlyRequest = intent
            return message
        }
        let available = income.map { $0 - target }
        guard let ceiling = intent.spendingCap ?? available ?? expected ?? (observed > 0 ? observed : nil) else {
            return reply("What allowance or spending limit should I use for \(month)?")
        }
        let limit = min(ceiling, available ?? ceiling)
        guard limit >= extra, (expected ?? 0) <= limit else {
            return reply("The \(month) plan is short by \(money(max(extra, expected ?? 0) - limit)). Which expense or savings target should change?")
        }
        let planned = min(limit, expected ?? limit)
        let pool = planned - extra
        let categories = baseline.categoryBreakdown.filter { $0.totalSpent > 0 }
        var allocations: [AIMonthlyAllocation] = []
        var remainder = pool
        for (index, item) in categories.enumerated() where remainder > 0 && observed > 0 {
            let share = index == categories.count - 1 ? remainder :
                min(remainder, LedgerCalculator.roundDecimal(pool * item.totalSpent / observed, scale: 2))
            if share > 0 { allocations.append(.init(category: item.name, amount: share)) }
            remainder -= share
        }
        if remainder > 0 { allocations.append(.init(category: "Unallocated", amount: remainder)) }
        if extra > 0 { allocations.append(.init(category: "Additional expenses", amount: extra)) }
        var lines = ["\(month) · Suggested monthly budget"]
        if let income { lines.append("Expected income \(money(income))") }
        lines.append("Spending up to \(money(planned))")
        if let saving = intent.monthlySaving { lines.append("Savings target \(money(saving))") }
        if let income, income - planned != intent.monthlySaving { lines.append("Left after spending \(money(income - planned))") }
        lines.append(history)
        lines.append(categories.isEmpty ? "No spending mix available. This is a starting point." :
                        "Suggested limits follow your recorded category mix.")
        if income == nil {
            if baseline.totalIncome > 0 {
                lines.append("Recorded income was \(money(baseline.totalIncome)). Should I use that estimate for \(month)?")
            } else {
                lines.append("What income do you expect for \(month) so I can check savings?")
            }
        }
        var plan = AIPlanGoal(id: UUID(), sourceResultID: baseline.resultID, title: "\(month) · Suggested budget",
            kind: .categoryRebalancing, targetAmount: planned, horizonMonths: intent.duration,
            baselineMonthlyIncome: baseline.totalIncome, baselineMonthlyExpense: observed,
            essentialMonthlyEstimate: 0, discretionaryMonthlyEstimate: 0, unclassifiedMonthlyEstimate: planned,
            assumptions: lines, risks: [], steps: allocations.map {
                AIPlanStep(title: $0.category, detail: "Suggested limit \(money($0.amount))", categoryName: $0.category)
            }, scenarios: [], createdAt: now, updatedAt: now)
        plan.monthlyAllocations = allocations
        plan.monthlyRequest = intent
        return reply(lines.joined(separator: "\n"), plan: plan)
    }
}

extension AIMonthlyBudgetIntent {
    /// Goal tools can choose a strategy, but only the user's stated assumptions may override records.
    nonisolated static func validatedGoal(_ proposal: AIToolCallPayload, text: String, memory: AIPlanningAssumptions) -> AIToolCallPayload {
        let lower = text.lowercased()
        let patch = userAmounts(lower)
        var args = proposal.arguments.filter { $0.key == "kind" }
        args["title"] = .string("Savings plan")
        let stated = amount("save|goal|target|purchase|afford|costs?|worth", in: lower)
        let goal = stated ?? memory.savingsGoalAmount
        args["target_amount"] = goal.map { .string(String(describing: $0)) }
        if let duration = lower.range(of: #"\b\d+\s+months?\b"#, options: .regularExpression) {
            args["horizon_months"] = .string(String(lower[duration].prefix(while: { $0.isNumber })))
        }
        args["assumed_monthly_income"] = patch.assumedMonthlyIncome.map { .string(String(describing: $0)) }
        args["expected_monthly_expenses"] = patch.expectedMonthlyExpenses.map { .string(String(describing: $0)) }
        args["additional_monthly_expense"] = patch.additionalMonthlyExpense.map { .string(String(describing: $0)) }
        args["current_savings_available"] = patch.currentSavingsAvailable.map { .string(String(describing: $0)) }
        return .init(name: proposal.name, arguments: args)
    }
}
