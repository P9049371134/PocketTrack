//
//  AIRequestRouter.swift
//  PocketTrack
//
//  Application-boundary request router preventing unnecessary personal financial
//  reads on general knowledge/chat turns (P7.1-05 & P7.1-06), handling clean
//  chart-format transformations (P7.1-08), and invoking compact model-driven routing
//  only on genuinely ambiguous prompts.
//

import Foundation

nonisolated enum AIRouteDecision: Equatable, Sendable {
    /// Ordinary conversation or general/financial theory without touching personal database records.
    case generalConversation(isFinancialEducation: Bool, maxResponseTokens: Int)
    /// User asked for personal PocketTrack data while in strict conversational `.chat` mode.
    case chatModePersonalBlocked
    case financialAccessBlocked
    /// User asked to transform an already-rendered chart's presentation (e.g., bar -> donut) using verified data.
    case transformLatestChart(targetKind: AIChartKind)
    /// Hypothetical planning assumption setup, partial update, or savings recall (never touches real ledger).
    case hypotheticalPlanningUpdate(patch: AIPlanningAssumptions, isUpdate: Bool, includeOriginalIncome: Bool)
    /// Financial query, analysis, planning, forecast, or draft creation with PocketTrack tools enabled.
    case financialPipeline(preferConciseMetrics: Bool, requestedMetrics: [AIRequestedMetric], includeFullTransactionList: Bool)
}

nonisolated enum AIRequestedMetric: String, Codable, Equatable, Sendable {
    case income
    case expenses
    case netCashflow
    case categoryBreakdown
    case friendBalances
    case budgets
}

nonisolated enum AIRequestRouter {
    /// Compact GBNF grammar for model-driven disambiguation of borderline requests only.
    static let routerGBNFGrammar = """
    root ::= "{" ws "\\"route\\"" ws ":" ws route-value ws "}"
    route-value ::= "\\"general\\"" | "\\"financial\\""
    ws ::= [ \\t\\n]*
    """

    static func route(
        userText: String,
        conversation: AIConversation,
        privacy: AIPrivacySettings,
        referenceDate: Date = .now,
        calendar: Calendar = .current,
        modelClassifier: ((String) async -> Bool?)? = nil
    ) async -> AIRouteDecision {
        let norm = AINaturalLanguageNormalizer.normalize(userText)
        let trimmed = norm.normalized
        let lower = norm.lowercase

        // -1. Casual greetings & brief acknowledgements never trigger ledger reads or unsolicited chart pitches.
        if norm.isPureGreeting || norm.isBriefAcknowledgement {
            return .generalConversation(
                isFinancialEducation: false,
                maxResponseTokens: 72
            )
        }

        // 0. If user asks specifically to change presentation of an existing verified chart, route to fast chart transformation (P7.1-08).
        if let requestedChartKind = detectChartTransformStyle(in: lower),
           case .none = FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: referenceDate, calendar: calendar),
           !lower.contains("upi"), !lower.contains("cash"), !lower.contains("category filter"),
           latestVerifiedChart(in: conversation) != nil,
           privacy.allowFinancialDataAccess,
           conversation.mode != .chat {
            return .transformLatestChart(targetKind: requestedChartKind)
        }

        if savingsComparison(lower, conversation: conversation) != nil || AIMonthlyBudgetIntent.requested(lower, prior: conversation.messages.last(where: { $0.role == .assistant })?.monthlyRequest) {
            guard conversation.mode != .chat else { return .chatModePersonalBlocked }
            guard privacy.allowFinancialDataAccess else { return .financialAccessBlocked }
            return .financialPipeline(preferConciseMetrics: true, requestedMetrics: [.budgets], includeFullTransactionList: false)
        }

        // 0.5. Incomplete fragment questions (e.g. "What is your...") route cleanly to general conversation without DB reads (Phase 7.2 §11).
        if looksLikeIncompleteQuestion(trimmed) && !containsPersonalFinancialSignal(lower: lower, referenceDate: referenceDate, calendar: calendar) {
            return .generalConversation(
                isFinancialEducation: false,
                maxResponseTokens: 140
            )
        }

        // 0.6. Hypothetical planning assumption setup, partial update, or pure savings recall (Phase 7.2 §6, §7, §9).
        if conversation.mode != .chat,
           let hypoRoute = detectHypotheticalPlanningRoute(userText: trimmed, lower: lower, existing: conversation.memory.planningAssumptions) {
            return hypoRoute
        }

        // 1. Respect Chat Mode boundary strictly unless user clearly asks to switch/handle personal query -> explain cleanly instead of silent reads.
        let requestedMetrics = detectRequestedMetrics(in: lower)
        let hasPersonalSignal = containsPersonalFinancialSignal(lower: lower, referenceDate: referenceDate, calendar: calendar)
            || AIRecordRead.resolve(lower, now: referenceDate) != nil
        let hasDomainFollowUp = containsFinancialFollowUpSignal(lower: lower, conversation: conversation)
        let hasGeneralExplanatoryShape = looksLikeGeneralKnowledgeOrTheory(lower: lower)

        if conversation.mode == .chat {
            if hasPersonalSignal {
                return .chatModePersonalBlocked
            }
            return .generalConversation(
                isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
                maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
            )
        }

        // 2. If financial data access is turned off, route safely to general conversation.
        guard privacy.allowFinancialDataAccess else {
            if hasPersonalSignal || hasDomainFollowUp {
                return .financialAccessBlocked
            }
            return .generalConversation(
                isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
                maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
            )
        }

        // 3. Explicit modes (.agent, .analysis, .planning) still allow unmistakable general questions cleanly when zero personal cues exist,
        //    while keeping strong affinity to personal finance whenever ambiguous.
        let asksAllTransactions = containsListAllTransactionsSignal(lower: lower)
        if hasPersonalSignal || hasDomainFollowUp || asksAllTransactions {
            let conciseOnly = requestedMetrics.count >= 2
                && (lower.contains("only") || lower.contains("just the") || lower.contains("figures") || lower.contains("three numbers"))
                && !lower.contains("chart")
                && !lower.contains("graph")
            return .financialPipeline(
                preferConciseMetrics: conciseOnly,
                requestedMetrics: requestedMetrics,
                includeFullTransactionList: asksAllTransactions
            )
        }

        if hasGeneralExplanatoryShape && !hasPersonalSignal {
            return .generalConversation(
                isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
                maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
            )
        }

        if conversation.mode == .agent || conversation.mode == .analysis || conversation.mode == .planning {
            if let modelClassifier, await modelClassifier(trimmed) == false {
                return .generalConversation(
                    isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
                    maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
                )
            }
            return .financialPipeline(
                preferConciseMetrics: false,
                requestedMetrics: requestedMetrics,
                includeFullTransactionList: false
            )
        }

        // 4. In `.auto`, run compact model-driven classifier ONLY for genuinely borderline queries rather than defaulting to financial reads.
        if let modelClassifier, let isFinancial = await modelClassifier(trimmed) {
            if isFinancial {
                return .financialPipeline(
                    preferConciseMetrics: false,
                    requestedMetrics: requestedMetrics,
                    includeFullTransactionList: false
                )
            } else {
                return .generalConversation(
                    isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
                    maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
                )
            }
        }

        // Deterministic fallback if no model classifier was provided for ambiguous input: stay non-intrusive unless financial cues appear.
        return .generalConversation(
            isFinancialEducation: hasGeneralFinanceKeywords(lower: lower),
            maxResponseTokens: recommendedGeneralTokenBudget(for: lower)
        )
    }

    static func latestVerifiedChart(in conversation: AIConversation) -> AIChartSpec? {
        for msg in conversation.messages.reversed() {
            if let lastChart = msg.charts.last(where: { !$0.points.isEmpty }) {
                return lastChart
            }
        }
        return nil
    }

    static func detectChartTransformStyle(in lower: String) -> AIChartKind? {
        let hasTransformVerb = lower.contains("change") || lower.contains("convert") || lower.contains("switch")
            || lower.contains("turn") || lower.contains("make it") || lower.contains("same data")
            || lower.contains("show as") || lower.contains("another format") || lower.contains("instead")
        guard hasTransformVerb else { return nil }

        if lower.contains("donut") || lower.contains("doughnut") || lower.contains("circular") || lower.contains("pie") || lower.contains("circle") || lower.contains("ring") {
            return .donut
        }
        if lower.contains("bar") {
            return .bar
        }
        if lower.contains("line") {
            return .line
        }
        if lower.contains("area") {
            return .area
        }
        return nil
    }

    static func detectRequestedMetrics(in lower: String) -> [AIRequestedMetric] {
        var found: [AIRequestedMetric] = []
        if lower.contains("income") || lower.contains("earned") || lower.contains("earnings") || lower.contains("salary") {
            found.append(.income)
        }
        if lower.contains("expense") || lower.contains("spend") || lower.contains("spent") || lower.contains("kharch") || lower.contains("expenditure") {
            found.append(.expenses)
        }
        if lower.contains("net cashflow") || lower.contains("cashflow") || lower.contains("cash flow") || lower.contains("net savings") {
            found.append(.netCashflow)
        }
        if lower.contains("category") || lower.contains("categories") {
            found.append(.categoryBreakdown)
        }
        if lower.contains("friend") || lower.contains("owes") || lower.contains("owe") || lower.contains("udhar") {
            found.append(.friendBalances)
        }
        if lower.contains("budget") {
            found.append(.budgets)
        }
        return found
    }

    private static func containsListAllTransactionsSignal(lower: String) -> Bool {
        let allCue = lower.contains("all transactions") || lower.contains("every transaction")
            || lower.contains("all expense") || lower.contains("all my expense")
            || lower.contains("list transactions") || lower.contains("show transactions")
            || lower.contains("list all")
        return allCue
    }

    static func containsPersonalFinancialSignal(
        lower: String,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) -> Bool {
        let personalPossessive = lower.contains("my ") || lower.contains("i ") || lower.contains("me ")
            || lower.contains("mine") || lower.contains("mera") || lower.contains("meri")
            || lower.contains("maza") || lower.contains("maaza") || lower.contains("amhi")
        let broadOverviewCues = [
            "extract all", "all information", "all my data", "all financial",
            "all my financial", "financial data", "my financial",
            "everything about my", "complete overview", "financial overview",
            "full overview", "full summary", "my ledger", "personal ledger",
            "all records", "all my records", "my records", "analyze all", "database", "how many categories", "total categories",
            "archived categories", "unused categories", "active categories",
            "how many transactions", "total transactions", "first transaction",
            "latest transaction", "largest expense", "biggest transaction", "biggest spending",
            "smallest expense", "average expense", "median expense", "median spending",
            "how many rupees", "all my spending", "all my expenses", "all my income",
            "how am i spending", "where do i waste", "waste money", "financial habits",
            "spending habits", "what can i improve", "financial situation",
            "where does most of my money go", "suggestions based on my", "suggestions how i spend",
            "help me save more money", "plan a goal", "plan my goal", "savings goal",
            "total for food", "total for groceries", "total for transport", "total for shopping",
            "total for bills", "total for health", "total for entertainment",
            "upi vs cash", "cash vs upi", "by category", "category wise"
        ]
        if broadOverviewCues.contains(where: { lower.contains($0) }) {
            return true
        }
        let personalWords = [
            "spend", "spent", "spending", "expenditure", "expenses", "expense",
            "income", "earned", "earnings", "salary", "cashflow", "cash flow", "net savings",
            "budget", "budgets", "transaction", "transactions", "upi", "receipt",
            "category", "categories", "category breakdown", "archived",
            "friend", "friends", "owes", "owe", "lent", "borrowed", "udhar", "udhari",
            "kharch", "kharcha", "kitna", "karch", "bachat", "hisaab", "hisab", "parat", "dile", "ghetle", "rupaye", "rupee", "rupees", "inr",
            "forecast", "anomaly", "anomalies", "recurring", "savings plan", "save ₹",
            "pockettrack", "chart", "graph", "donut", "bar chart", "line chart", "plot",
            "log ₹", "add ₹", "record ₹", "delete transaction", "edit transaction",
            "overview", "extract", "ledger"
        ]
        if lower.contains("₹") || lower.range(of: #"\b20\d{2}-(?:0[1-9]|1[0-2])\b"#, options: .regularExpression) != nil {
            return true
        }
        // Any explicit or relative natural-language date paired with spending/financial cues or standalone temporal query.
        if case .resolved = FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: referenceDate, calendar: calendar) {
            if !looksLikeGeneralKnowledgeOrTheory(lower: lower) || personalPossessive || lower.contains("spend") || lower.contains("spent") || lower.contains("rupee") || lower.contains("expense") || lower.contains("income") || lower.contains("transaction") {
                return true
            }
        }
        if case .ambiguous = FinancialQueryService.resolveNaturalDateExpression(in: lower, referenceDate: referenceDate, calendar: calendar) {
            return true
        }
        if lower.contains("this month") || lower.contains("last month") || lower.contains("today") || lower.contains("yesterday") || lower.contains("this week") || lower.contains("last week") || lower.contains("this year") || lower.contains("last year") {
            return true
        }
        for kw in personalWords where lower.contains(kw) {
            if kw == "income" || kw == "budget" || kw == "cashflow" || kw == "cash flow" || kw == "chart" || kw == "upi" || kw == "expenses" || kw == "expense" || kw == "transaction" || kw == "category" || kw == "categories" || kw == "overview" || kw == "extract" || kw == "ledger" {
                if !looksLikeGeneralKnowledgeOrTheory(lower: lower) || personalPossessive {
                    return true
                }
            } else {
                return true
            }
        }
        return false
    }

    private static func containsFinancialFollowUpSignal(lower: String, conversation: AIConversation) -> Bool {
        let hasPriorFinancialContext = conversation.messages.contains(where: { $0.usedFinancialData })
            || conversation.memory.activePeriodPresetRaw != nil
            || conversation.memory.activeCategoryName != nil
        guard hasPriorFinancialContext else { return false }
        let followUpMarkers = [
            "chart it", "chart that", "same period", "same filters", "break it down", "break that down", "same category", "those transactions", "that chart", "this chart", "those categories", "the three figures",
            "previous savings target", "assumption", "update the income",
            "earlier month", "last month instead", "same data", "change it to",
            "make it ", "and cash?", "and upi?", "what about ", "how about ",
            "by category", "only ", "just ", "compare both", "compare them",
            "biggest transaction", "largest transaction", "how can i reduce", "how to reduce"
        ]
        if followUpMarkers.contains(where: { lower.contains($0) }) {
            return true
        }
        return false
    }

    private static func looksLikeGeneralKnowledgeOrTheory(lower: String) -> Bool {
        let prefixes = [
            "explain ", "what is ", "what are ", "how does ", "how do ", "define ",
            "why is ", "why does ", "tell me about ", "can you explain ", "give me an overview",
            "hello", "hi ", "hi!", "hey", "good morning", "good evening", "thank"
        ]
        return prefixes.contains(where: { lower.hasPrefix($0) || lower.contains("explain ") || lower.contains("in simple words") })
    }

    static func detectHypotheticalPlanningRoute(
        userText: String,
        lower: String,
        existing: AIPlanningAssumptions
    ) -> AIRouteDecision? {
        let patch = AIContextBuilder.extractNLPlanningAssumptions(from: userText)
        let hasHypotheticalCue = lower.contains("hypothetical") || lower.contains("assume ") || lower.contains("suppose ")
            || lower.contains("planning assumption") || lower.contains("expected monthly income")
            || lower.contains("keep my expenses unchanged") || lower.contains("expenses unchanged")
        let isPureGoalBuild = lower.contains("save ₹") && (lower.contains("in ") && lower.contains("month"))

        // Explicit setup or partial update (without asking for full multi-scenario goal planning or actual DB records).
        if !patch.isEmpty && !isPureGoalBuild && (hasHypotheticalCue || existing.hasCompleteHypotheticalMonthlyBudget) {
            let isUpdate = existing.assumedMonthlyIncome != nil || existing.expectedMonthlyExpenses != nil
                || lower.contains("change ") || lower.contains("update ") || lower.contains("revise ") || lower.contains("modify ")
            let includeOriginal = lower.contains("original") || isUpdate
            return .hypotheticalPlanningUpdate(patch: patch, isUpdate: isUpdate, includeOriginalIncome: includeOriginal)
        }

        // Pure recall of active hypothetical savings/shortfall (no request for actual recorded December/ledger spending).
        let asksActualLedger = lower.contains("this month") || lower.contains("last month") || lower.contains("recorded")
            || lower.contains("actual") || lower.contains("transaction") || lower.contains("category") || lower.contains("chart")
        let asksHypotheticalRecall = lower.contains("how much can i save") || lower.contains("original income")
            || lower.contains("monthly shortfall") || lower.contains("what was my original")
        if existing.hasCompleteHypotheticalMonthlyBudget && asksHypotheticalRecall && !asksActualLedger {
            let includeOriginal = lower.contains("original") || (existing.originalAssumedMonthlyIncome != nil && existing.originalAssumedMonthlyIncome != existing.assumedMonthlyIncome)
            return .hypotheticalPlanningUpdate(patch: .none, isUpdate: false, includeOriginalIncome: includeOriginal)
        }

        return nil
    }

    private static func looksLikeIncompleteQuestion(_ trimmed: String) -> Bool {
        if trimmed.hasSuffix("...") || trimmed.hasSuffix("…") {
            let words = trimmed.split(whereSeparator: { $0.isWhitespace })
            if words.count <= 5 {
                return true
            }
        }
        return false
    }

    private static func hasGeneralFinanceKeywords(lower: String) -> Bool {
        let cues = ["compound interest", "50/30/20", "emergency fund", "inflation", "sip", "mutual fund", "tax", "credit score", "budgeting rule", "interest"]
        return cues.contains(where: { lower.contains($0) })
    }

    private static func recommendedGeneralTokenBudget(for lower: String) -> Int {
        if lower.contains("three sentences") || lower.contains("3 sentences") || lower.contains("one sentence") || lower.contains("short") {
            return 180
        }
        if lower.contains("detail") || lower.contains("step by step") {
            return 480
        }
        return 300
    }
}

extension AIRequestRouter {
    /// A single savings goal with an explicit deadline. Leave multi-goal and open-ended
    /// strategy questions to the existing reasoning pipeline.
    nonisolated static func savingsComparison(_ text: String, conversation: AIConversation) -> AIToolCallPayload? {
        let lower = text.lowercased()
        let previous = conversation.messages.last { $0.role != .user }
        guard previous?.turnStatus == .awaitingInput || lower.contains("sav") else { return nil }
        let base = AIToolCallPayload(name: "build_financial_plan", arguments: ["kind": .string("savings_goal")])
        var args = AIMonthlyBudgetIntent.validatedGoal(base, text: text, memory: .none).arguments
        if let previous, previous.turnStatus == .awaitingInput, let plan = previous.plans.first,
           let basis = plan.savingsBasis, args["target_amount"] == nil {
            let raw = lower.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "₹", with: "").replacingOccurrences(of: ",", with: "")
            let missing = !basis.incomeKnown ? "assumed_monthly_income" : "expected_monthly_expenses"
            if let value = AnyCodableValue.string(raw).planningAmount { args[missing] = .string(String(describing: value)) }
            guard args[missing] != nil else { return nil }
            args["target_amount"] = .string(String(describing: plan.targetAmount))
            args["horizon_months"] = .string(String(plan.horizonMonths))
        } else {
            guard lower.range(of: #"\b(save|saving|savings)\b"#, options: .regularExpression) != nil,
                  lower.range(of: #"\b(compare|scenarios?|options|recent expenses|recent spending|feasible|realistic)\b"#, options: .regularExpression) != nil,
                  lower.range(of: #"\b(invest\w*|interest|loan|debt|versus|vs|inflation|per month|each month)\b"#, options: .regularExpression) == nil,
                  lower.range(of: #"\d+\s+months?.*\d+\s+months?"#, options: .regularExpression) == nil,
                  args["target_amount"]?.decimalValue != nil, args["horizon_months"]?.intValue != nil else { return nil }
        }
        return .init(name: base.name, arguments: args)
    }
}
