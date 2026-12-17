//
//  AISemanticQueryResolver.swift
//  PocketTrack
//
//  Deterministic semantic financial query parser, multi-turn follow-up resolver,
//  and authoritative Decimal execution engine for PocketTrack Intelligence.
//

import Foundation
import SwiftData

nonisolated enum AISemanticOperation: String, Codable, Equatable, Sendable {
    case summary
    case netCashflow
    case largestExpense
    case smallestExpense
    case averageSpending
    case medianSpending
    case categoryBreakdown
    case highestCategories
    case categoryTotal
    case transactionCount
    case paymentComparison
    case merchantSpending
    case periodComparison
    case friendBalances
    case outstandingPayments
    case budgetUsage
    case completeAnalysis
    case reductionAdvice
    case goalClarification
}

struct AISemanticQueryPlan: Equatable, Sendable {
    let operation: AISemanticOperation
    let preset: AIQueryPeriodPreset
    let monthYYYYMM: String?
    let customStartISO: String?
    let customEndISO: String?
    let categoryFilter: String?
    let merchantKeyword: String?
    let paymentMethod: PaymentMethod?
    let transactionType: TransactionType?
    let sortByLargest: Bool
    let limit: Int
    let comparisonPrimaryPreset: AIQueryPeriodPreset?
    let comparisonSecondaryPreset: AIQueryPeriodPreset?
    let comparisonPrimaryMonth: String?
    let comparisonSecondaryMonth: String?
    let wantsChart: Bool
    let preferredChartKind: AIChartKind
    let wantsList: Bool
    let includeZeroCategories: Bool
    let isFollowUp: Bool
    let isFilteredScope: Bool
}

struct AICompleteAnalysisBrief: Equatable, Sendable {
    struct CategoryHighlight: Equatable, Sendable {
        let name: String
        let totalSpent: Decimal
        let sharePercent: Decimal
        let count: Int
    }

    let periodLabel: String
    let startISO: String
    let endISO: String
    let totalPersonalTransactions: Int
    let expenseCount: Int
    let incomeCount: Int
    let totalIncome: Decimal
    let totalExpenses: Decimal
    let netCashflow: Decimal
    let averageDailySpending: Decimal
    let averageExpense: Decimal
    let medianExpense: Decimal?
    let upiExpenses: Decimal
    let cashExpenses: Decimal
    let upiExpenseCount: Int
    let cashExpenseCount: Int
    let largestExpense: AITransactionSnippet?
    let topCategories: [CategoryHighlight]
    let recurringCandidateSummary: [String]
    let anomalySummary: [String]
    let exceededBudgetTitles: [String]
    let warningBudgetTitles: [String]
    let weekdayAveragePerTx: Decimal
    let weekendAveragePerTx: Decimal
    let friendOwedToUser: Decimal
    let friendUserOwes: Decimal
    let hasSufficientHistory: Bool
    let dataSufficiencyNote: String
    let evidencePromptBlock: String
    let deterministicNarrative: String
}

@MainActor
enum AISemanticQueryResolver {
    enum Resolution: Sendable {
        case goalClarificationNeeded(question: String)
        case genuineAmbiguity(question: String)
        case completeFinancialAnalysis(AISemanticQueryPlan)
        case semanticQuery(AISemanticQueryPlan)
        case none
    }

    static func resolve(
        userText: String,
        conversation: AIConversation,
        context: ModelContext,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> Resolution {
        let normalized = AINaturalLanguageNormalizer.normalize(userText)
        let lower = normalized.lowercase
        guard !lower.isEmpty else { return .none }

        func matches(_ pattern: String) -> Bool {
            lower.range(of: pattern, options: .regularExpression) != nil
        }

        // Pure greeting / acknowledgement / general non-financial questions should never run tools.
        if normalized.isPureGreeting || normalized.isBriefAcknowledgement {
            return .none
        }

        // Let explicit monthly budget planning and chart transforms stay on their specialized routers.
        if AIMonthlyBudgetIntent.requested(
            normalized.normalized,
            prior: conversation.messages.reversed().compactMap(\.monthlyRequest).first
        ) {
            return .none
        }

        // Incomplete trailing fragment like "What is your..." or "Show"
        if normalized.isIncompleteFragment && !matches(#"\b(?:by category|only food)\b"#) {
            return .none
        }

        // Ambiguous slash date (e.g. "03/04/2026")
        if case .ambiguous(let msg) = FinancialQueryService.resolveNaturalDateExpression(
            in: normalized.normalized,
            referenceDate: referenceDate,
            calendar: calendar
        ) {
            return .genuineAmbiguity(question: msg)
        }

        // Goal / financial plan request without target amount or horizon ("Can you plan a gol for me")
        let hasPlanActionVerb = matches(#"\b(?:plan|set|create|make|build|start)\b"#)
        let hasGoalWord = matches(#"\b(?:goal|savings?\s+plan|financial\s+plan|savings?\s+target)\b"#)
        let hasNumericAmount = matches(#"(?:₹|rs\.?|inr|\d{3,})"#)
        let hasHorizonCue = matches(#"\b(?:\d+\s+(?:months?|weeks?|years?)|in\s+(?:a|one|two|three|six|twelve)\s+(?:months?|years?)|next\s+\d+\s+months?|by\s+(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec))"#)
        if hasPlanActionVerb && hasGoalWord && !hasNumericAmount && !hasHorizonCue {
            return .goalClarificationNeeded(
                question: "I can help you build a realistic savings goal. What target amount (in ₹) would you like to save, and over how many months?"
            )
        }

        // Note: explicit target/horizon goal planning should flow through existing build_financial_plan tools cleanly
        if hasGoalWord && hasNumericAmount {
            return .none
        }

        // Explicit write/draft requests stay with agent tool pipeline
        if matches(#"\b(?:add expense|add income|log transaction|create transaction|delete transaction|edit transaction|set budget|update budget|split with|remind|owe|paid)\b"#)
            && matches(#"(?:₹|rs\.?|inr|\d+)"#)
            && !matches(#"\b(?:show|how much|what was|total|find|compare|analyze|summarize|who owes|whom i owe)\b"#) {
            return .none
        }

        // Check live categories from SwiftData first
        let categories = (try? context.fetch(FetchDescriptor<Category>())) ?? []
        let matchedCategory = matchCategory(in: lower, categories: categories)

        // Period resolution (plus conversation follow-up fallback)
        let resolvedPeriod = resolvePeriod(
            in: lower,
            conversation: conversation,
            referenceDate: referenceDate,
            calendar: calendar
        )
        let hasExplicitPeriod = resolvedPeriod.hasExplicitPeriod

        let paymentMethod: PaymentMethod? = {
            if matches(#"\b(?:upi|gpay|google pay|phonepe|paytm|bhim)\b"#) && !matches(#"\b(?:vs|versus|or|and)\b"#) {
                return .upi
            }
            if matches(#"\bcash\b"#) && !matches(#"\b(?:vs|versus|or|and)\b"#) {
                return .cash
            }
            return nil
        }()

        let wantsChart = matches(#"\b(?:chart|graph|plot|visuali[sz]e|pie|donut|bar|line|area)\b"#)
        let preferredChartKind: AIChartKind = {
            if matches(#"\b(?:donut|pie|doughnut|ring|circular)\b"#) { return .donut }
            if matches(#"\b(?:line)\b"#) { return .line }
            if matches(#"\b(?:area)\b"#) { return .area }
            if matches(#"\b(?:compar|vs|versus)\b"#) { return .comparison }
            return .bar
        }()
        let wantsList = matches(#"\b(?:list|show transactions|show all transactions|transactions list|every transaction|entries|recent records)\b"#)
        let includeZeros = matches(#"\b(?:including zero|zero spending|zero expenses|unused categories|all categories including)\b"#)

        // 1. Reduction advice follow-up ("How can I reduce it?", "How do I cut that down?")
        if matches(#"\b(?:how (?:can|do|should) i reduce (?:it|that|this|these|my spending)|how to reduce (?:it|that)|cut down on (?:it|that)|save on (?:it|that))\b"#) {
            let inheritedCategory = matchedCategory ?? conversation.memory.activeCategoryName
            let inheritedPreset = AIQueryPeriodPreset(rawValue: conversation.memory.activePeriodPresetRaw ?? "") ?? .thisMonth
            let plan = AISemanticQueryPlan(
                operation: .reductionAdvice,
                preset: inheritedPreset,
                monthYYYYMM: conversation.memory.activeMonthISO,
                customStartISO: conversation.memory.activeStartISO,
                customEndISO: conversation.memory.activeEndISO,
                categoryFilter: inheritedCategory,
                merchantKeyword: nil,
                paymentMethod: nil,
                transactionType: .expense,
                sortByLargest: true,
                limit: 8,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: true,
                isFilteredScope: inheritedCategory != nil
            )
            return .completeFinancialAnalysis(plan)
        }

        // 2. Complete Financial Analysis (Priority 3)
        // Intentionally excludes bounded N-month queries without holistic advice cues so mock multi-pass tests stay unchanged.
        let isHolisticAnalysisQuery =
            matches(#"\b(?:all records|all my records|all financial|everything about my (?:spending|finances|money)|entire history)\b"#)
            || matches(#"\b(?:how am i spending|where (?:do|am) i waste|waste money|wasting money)\b"#)
            || matches(#"\b(?:financial habits|spending habits|spending behaviour|spending behavior|what can i improve|financial situation)\b"#)
            || matches(#"\b(?:give me (?:some )?suggestions|suggestions (?:for|on|how) (?:my|i)|help me save more money|where does most of my money go|something interesting about my spending)\b"#)
            || matches(#"\b(?:clearest opportunities to reduce|weekday versus weekend|spending rhythm and payment habits)\b"#)

        if isHolisticAnalysisQuery {
            let preset: AIQueryPeriodPreset = hasExplicitPeriod ? resolvedPeriod.preset : .allTime
            let plan = AISemanticQueryPlan(
                operation: .completeAnalysis,
                preset: preset,
                monthYYYYMM: hasExplicitPeriod ? resolvedPeriod.monthYYYYMM : nil,
                customStartISO: hasExplicitPeriod ? resolvedPeriod.startISO : nil,
                customEndISO: hasExplicitPeriod ? resolvedPeriod.endISO : nil,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: false,
                limit: 12,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: matchedCategory != nil
            )
            return .completeFinancialAnalysis(plan)
        }

        // 3. Explicit multi-turn comparison follow-up ("Compare both", "Compare this month vs last month", "Why did I spend more")
        let isCompareBothFollowUp = matches(#"\b(?:compare (?:both|them|these|those)|compare against previous)\b"#)
        let isExplicitPeriodCompare = matches(#"\b(?:compare|vs|versus|why did .* spend more|change during)\b"#)
            && (matches(#"\b(?:last month|previous|month|period|week|year)\b"#) || isCompareBothFollowUp)
            && !matches(#"\b(?:upi|cash|payment)\b"#)

        if isCompareBothFollowUp || isExplicitPeriodCompare {
            let primaryPreset: AIQueryPeriodPreset
            let secondaryPreset: AIQueryPeriodPreset
            let primaryMonth: String?
            let secondaryMonth: String?

            if isCompareBothFollowUp,
               let prevPresetRaw = conversation.memory.previousPeriodPresetRaw,
               let prevPreset = AIQueryPeriodPreset(rawValue: prevPresetRaw) {
                primaryPreset = AIQueryPeriodPreset(rawValue: conversation.memory.activePeriodPresetRaw ?? "") ?? .lastMonth
                secondaryPreset = prevPreset
                primaryMonth = conversation.memory.activeMonthISO
                secondaryMonth = conversation.memory.previousMonthISO
            } else {
                primaryPreset = resolvedPeriod.preset == .lastMonth ? .thisMonth : (hasExplicitPeriod ? resolvedPeriod.preset : .thisMonth)
                secondaryPreset = resolvedPeriod.preset == .lastMonth ? .lastMonth : .lastMonth
                primaryMonth = resolvedPeriod.monthYYYYMM
                secondaryMonth = conversation.memory.previousMonthISO
            }

            let inheritedCat = matchedCategory ?? (isCompareBothFollowUp ? conversation.memory.activeCategoryName : nil)
            let plan = AISemanticQueryPlan(
                operation: .periodComparison,
                preset: primaryPreset,
                monthYYYYMM: primaryMonth,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: inheritedCat,
                merchantKeyword: nil,
                paymentMethod: nil,
                transactionType: .expense,
                sortByLargest: false,
                limit: 12,
                comparisonPrimaryPreset: primaryPreset,
                comparisonSecondaryPreset: secondaryPreset,
                comparisonPrimaryMonth: primaryMonth,
                comparisonSecondaryMonth: secondaryMonth,
                wantsChart: wantsChart,
                preferredChartKind: wantsChart ? preferredChartKind : .comparison,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: isCompareBothFollowUp,
                isFilteredScope: inheritedCat != nil
            )
            return .semanticQuery(plan)
        }

        // 4. Payment method comparison ("UPI vs cash", "Compare UPI and cash", "UPI or cash")
        if matches(#"\b(?:upi|gpay|phonepe|paytm)\b"#) && matches(#"\bcash\b"#)
            && matches(#"\b(?:vs|versus|compare|or|more|less|split|breakdown|difference|most)\b"#) {
            let plan = AISemanticQueryPlan(
                operation: .paymentComparison,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: nil,
                transactionType: .expense,
                sortByLargest: false,
                limit: 12,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: matchedCategory != nil
            )
            return .semanticQuery(plan)
        }

        // 5. Friend balances / outstanding payments (strictly isolated from personal cashflow)
        if matches(#"\b(?:who owes me|whom i owe|friends? balance|friend ledger|friend debts?|outstanding (?:payments?|balances?|from friends?)|receivable|payable|udhari|hisab|hisaab)\b"#) {
            let plan = AISemanticQueryPlan(
                operation: matches(#"\boutstanding\b"#) ? .outstandingPayments : .friendBalances,
                preset: .allTime,
                monthYYYYMM: nil,
                customStartISO: nil,
                customEndISO: nil,
                categoryFilter: nil,
                merchantKeyword: nil,
                paymentMethod: nil,
                transactionType: nil,
                sortByLargest: false,
                limit: 20,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: false
            )
            return .semanticQuery(plan)
        }

        // 6. Largest / Biggest individual expense ("Can you find the biggest spending amount", "What was the biggest transaction?")
        let isLargestQuery = matches(#"\b(?:biggest|largest|highest|max(?:imum)?|most\s+expensive|costliest|top\s+(?:expense|spending|transaction))\b"#)
            && !matches(#"\b(?:highest\s+(?:spending\s+)?categor(?:y|ies)|top\s+categor(?:y|ies))\b"#)
        if isLargestQuery {
            let activePeriodFallback: AIQueryPeriodPreset = {
                if hasExplicitPeriod { return resolvedPeriod.preset }
                if let prev = conversation.memory.activePeriodPresetRaw,
                   let preset = AIQueryPeriodPreset(rawValue: prev) {
                    return preset
                }
                return .allTime
            }()
            let useExplicitOrMemoryDates = hasExplicitPeriod || conversation.memory.activePeriodPresetRaw != nil
            let startISO = useExplicitOrMemoryDates ? (hasExplicitPeriod ? resolvedPeriod.startISO : conversation.memory.activeStartISO) : nil
            let endISO = useExplicitOrMemoryDates ? (hasExplicitPeriod ? resolvedPeriod.endISO : conversation.memory.activeEndISO) : nil
            let monthISO = useExplicitOrMemoryDates ? (hasExplicitPeriod ? resolvedPeriod.monthYYYYMM : conversation.memory.activeMonthISO) : nil

            let plan = AISemanticQueryPlan(
                operation: .largestExpense,
                preset: activePeriodFallback,
                monthYYYYMM: monthISO,
                customStartISO: startISO,
                customEndISO: endISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: true,
                limit: 5,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: wantsList,
                includeZeroCategories: false,
                isFollowUp: !hasExplicitPeriod && conversation.memory.activePeriodPresetRaw != nil,
                isFilteredScope: matchedCategory != nil || paymentMethod != nil
            )
            return .semanticQuery(plan)
        }

        // 7. Smallest / Cheapest individual expense
        if matches(#"\b(?:smallest|lowest|min(?:imum)?|cheapest|least\s+expensive)\b"#)
            && !matches(#"\bcategor(?:y|ies)\b"#) {
            let activePreset = hasExplicitPeriod ? resolvedPeriod.preset : (AIQueryPeriodPreset(rawValue: conversation.memory.activePeriodPresetRaw ?? "") ?? .allTime)
            let plan = AISemanticQueryPlan(
                operation: .smallestExpense,
                preset: activePreset,
                monthYYYYMM: hasExplicitPeriod ? resolvedPeriod.monthYYYYMM : conversation.memory.activeMonthISO,
                customStartISO: hasExplicitPeriod ? resolvedPeriod.startISO : conversation.memory.activeStartISO,
                customEndISO: hasExplicitPeriod ? resolvedPeriod.endISO : conversation.memory.activeEndISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: false,
                limit: 5,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: !hasExplicitPeriod && conversation.memory.activePeriodPresetRaw != nil,
                isFilteredScope: matchedCategory != nil || paymentMethod != nil
            )
            return .semanticQuery(plan)
        }

        // 8. Median or Average spending
        if matches(#"\bmedian\b"#) || (matches(#"\b(?:average|avg|mean)\b"#) && matches(#"\b(?:spend|spending|expense|expenses|daily|transaction|kharch)\b"#)) {
            let op: AISemanticOperation = matches(#"\bmedian\b"#) ? .medianSpending : .averageSpending
            let plan = AISemanticQueryPlan(
                operation: op,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: false,
                limit: 10,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: !hasExplicitPeriod && conversation.memory.activePeriodPresetRaw != nil,
                isFilteredScope: matchedCategory != nil || paymentMethod != nil
            )
            return .semanticQuery(plan)
        }

        // 9. Category breakdown follow-up or explicit ("By category", "highest spending categories", "by category chart")
        // Explicitly EXCLUDES category table inventory questions ("how many categories", "archived categories", "unused categories")
        let isMetadataInventoryQuestion = matches(#"\b(?:how many (?:active |archived |unused )?categories|list (?:all )?categories|category (?:inventory|table|list|setup)|archived categories|unused categories)\b"#)
        if !isMetadataInventoryQuestion
            && !matches(#"\b(?:income|earnings?|cash\s*flow|financial\s+overview|spending\s+and\s+income)\b"#)
            && matches(#"\b(?:by\s+category|category\s+breakdown|category[\s-]+wise|each\s+category|per\s+category|highest\s+(?:spending\s+)?categor(?:y|ies)|top\s+categor(?:y|ies)|most\s+spent\s+category)\b"#) {
            let op: AISemanticOperation = matches(#"\b(?:highest|top|most)\b"#) ? .highestCategories : .categoryBreakdown
            let isFollowUp = !hasExplicitPeriod && conversation.memory.activePeriodPresetRaw != nil
            let plan = AISemanticQueryPlan(
                operation: op,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: nil,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: false,
                limit: 15,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: false,
                includeZeroCategories: includeZeros,
                isFollowUp: isFollowUp,
                isFilteredScope: paymentMethod != nil
            )
            return .semanticQuery(plan)
        }

        // 10. Follow-up filters & period shifts ("Only food", "Just transport", "How about last month?", "Only UPI")
        let isOnlyFilterFollowUp = matches(#"^(?:only|just|filter(?:ed)?\s+(?:by|to)?|show\s+only)\s+"#)
            || matches(#"^(?:what|how)\s+about\s+"#)
            || matches(#"^(?:show\s+)?that\s+in\s+(?:a\s+)?(?:donut|pie|bar|line|area)\s+chart\b"#)
        let hasActivePriorTopic = conversation.memory.activePeriodPresetRaw != nil
            || conversation.memory.activeCategoryName != nil
            || conversation.messages.contains(where: { $0.verifiedScope != nil })

        if isOnlyFilterFollowUp && hasActivePriorTopic {
            let effectiveCategory = matchedCategory ?? (matches(#"^(?:what|how)\s+about\b"#) || wantsChart ? conversation.memory.activeCategoryName : nil)
            let effectivePayment = paymentMethod ?? (matches(#"^(?:what|how)\s+about\b"#) || wantsChart ? PaymentMethod(rawValue: conversation.memory.activePaymentMethodRaw ?? "") : nil)
            let effectiveTxType: TransactionType? = {
                if matches(#"\bincome\b"#) && !matches(#"\b(?:spend|expense)\b"#) { return .income }
                if matches(#"\b(?:expense|spending|spend)\b"#) { return .expense }
                if let raw = conversation.memory.activeTransactionTypeRaw, let priorType = TransactionType(rawValue: raw) {
                    return priorType
                }
                return effectiveCategory != nil ? .expense : nil
            }()
            let op: AISemanticOperation = {
                if effectiveCategory != nil { return .categoryTotal }
                if conversation.memory.activeOperationRaw == AISemanticOperation.categoryBreakdown.rawValue {
                    return .categoryBreakdown
                }
                return .summary
            }()
            let plan = AISemanticQueryPlan(
                operation: op,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: effectiveCategory,
                merchantKeyword: nil,
                paymentMethod: effectivePayment,
                transactionType: effectiveTxType,
                sortByLargest: false,
                limit: 15,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: wantsList,
                includeZeroCategories: includeZeros,
                isFollowUp: true,
                isFilteredScope: effectiveCategory != nil || effectivePayment != nil
            )
            return .semanticQuery(plan)
        }

        // 11. Filtered category spending ("What was the total for food this month?", "How much on groceries last week?")
        let hasFinancialQuestionCue = matches(#"\b(?:total|how much|spent|spend|spending|expense|expenses|income|summary|summarize|show|count|how many|transaction|transactions|kharch|kitna|kitne|hisaab|bachat)\b|₹"#)
        if let matchedCategory, (hasFinancialQuestionCue || hasExplicitPeriod || paymentMethod != nil) {
            let isCount = matches(#"\b(?:how many|count|number of)\b"#) && !matches(#"\b(?:how many (?:rupees|rs|inr))\b"#)
            let isIncome = matches(#"\bincome\b"#) && !matches(#"\b(?:spend|expense|spending)\b"#)
            let plan = AISemanticQueryPlan(
                operation: isCount ? .transactionCount : .categoryTotal,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: isIncome ? .income : .expense,
                sortByLargest: false,
                limit: wantsList ? 25 : 12,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: wantsList,
                includeZeroCategories: includeZeros,
                isFollowUp: false,
                isFilteredScope: true
            )
            return .semanticQuery(plan)
        }

        // 12. Merchant / note keyword query ("How much did I spend on Swiggy?", "Spending at Uber this month")
        if let merchantKeyword = extractMerchantKeyword(from: lower, matchedCategory: matchedCategory), hasFinancialQuestionCue {
            let plan = AISemanticQueryPlan(
                operation: .merchantSpending,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: nil,
                merchantKeyword: merchantKeyword,
                paymentMethod: paymentMethod,
                transactionType: .expense,
                sortByLargest: false,
                limit: 15,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: true,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: true
            )
            return .semanticQuery(plan)
        }

        // 13. Budget usage ("budget status", "budget progress", "remaining budget")
        if matches(#"\b(?:budget usage|budget progress|remaining budget|over budget|exceeded budget|my budgets?)\b"#)
            && !matches(#"\b(?:set|create|edit|make|plan)\b"#) {
            let plan = AISemanticQueryPlan(
                operation: .budgetUsage,
                preset: hasExplicitPeriod ? resolvedPeriod.preset : .thisMonth,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: matchedCategory,
                merchantKeyword: nil,
                paymentMethod: nil,
                transactionType: nil,
                sortByLargest: false,
                limit: 12,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: false
            )
            return .semanticQuery(plan)
        }

        // 14. Explicit net cashflow / total summary requests (when unambiguously asking for personal summary/net/count)
        let isCountQuery = matches(#"\b(?:how many|number of|count of)\b"#)
            && matches(#"\b(?:transactions?|expenses?|incomes?|payments?|entries)\b"#)
            && !matches(#"\b(?:how many (?:rupees|rs|inr)|categor(?:y|ies))\b"#)
        if isCountQuery {
            let txType: TransactionType? = matches(#"\b(?:expense|expenses|spending)\b"#) ? .expense
                : matches(#"\b(?:income|incomes|salary)\b"#) ? .income : nil
            let plan = AISemanticQueryPlan(
                operation: .transactionCount,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: nil,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: txType,
                sortByLargest: false,
                limit: 15,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: false,
                preferredChartKind: .bar,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: paymentMethod != nil || txType != nil
            )
            return .semanticQuery(plan)
        }

        if matches(#"\b(?:net cashflow|net cash flow|net savings|cashflow)\b"#) && !matches(#"\btrend|last \d+ months\b"#) {
            let plan = AISemanticQueryPlan(
                operation: .netCashflow,
                preset: resolvedPeriod.preset,
                monthYYYYMM: resolvedPeriod.monthYYYYMM,
                customStartISO: resolvedPeriod.startISO,
                customEndISO: resolvedPeriod.endISO,
                categoryFilter: nil,
                merchantKeyword: nil,
                paymentMethod: paymentMethod,
                transactionType: nil,
                sortByLargest: false,
                limit: 12,
                comparisonPrimaryPreset: nil,
                comparisonSecondaryPreset: nil,
                comparisonPrimaryMonth: nil,
                comparisonSecondaryMonth: nil,
                wantsChart: wantsChart,
                preferredChartKind: preferredChartKind,
                wantsList: false,
                includeZeroCategories: false,
                isFollowUp: false,
                isFilteredScope: false
            )
            return .semanticQuery(plan)
        }

        return .none
    }

    // MARK: - Complete Analysis Execution (Priority 3)

    static func prepareCompleteAnalysisEvidence(
        plan: AISemanticQueryPlan,
        in context: ModelContext,
        privacy: AIPrivacySettings,
        isAppLocked: Bool,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> (brief: AICompleteAnalysisBrief, toolOutputs: [AIToolExecutionOutput], primarySnapshot: AIFinancialSnapshotQueryResult?) {
        var outputs: [AIToolExecutionOutput] = []

        // 1. Overview or explicit period snapshot
        let primarySnapshot: AIFinancialSnapshotQueryResult?
        if plan.preset != .allTime || plan.categoryFilter != nil || plan.customStartISO != nil || plan.monthYYYYMM != nil {
            var args = buildPeriodArguments(preset: plan.preset, monthYYYYMM: plan.monthYYYYMM, startISO: plan.customStartISO, endISO: plan.customEndISO)
            if let cat = plan.categoryFilter {
                args["category"] = .string(cat)
            }
            if let pm = plan.paymentMethod {
                args["payment_method"] = .string(pm.rawValue)
            }
            let out = AIToolRegistry.execute(
                call: AIToolCallPayload(name: "query_financial_summary", arguments: args),
                in: context,
                privacy: privacy,
                isAppLocked: isAppLocked,
                referenceDate: referenceDate
            )
            outputs.append(out)
            primarySnapshot = out.snapshotResult
        } else {
            let overviewOut = AIToolRegistry.execute(
                call: AIToolCallPayload(name: "get_financial_overview", arguments: [:]),
                in: context,
                privacy: privacy,
                isAppLocked: isAppLocked,
                referenceDate: referenceDate
            )
            outputs.append(overviewOut)
            primarySnapshot = nil
        }

        // 2. Multi-month trend / habits / recurring / weekday vs weekend
        let historyOut = AIToolRegistry.execute(
            call: AIToolCallPayload(name: "analyze_spending_history", arguments: ["months_back": .number(12)]),
            in: context,
            privacy: privacy,
            isAppLocked: isAppLocked,
            referenceDate: referenceDate
        )
        outputs.append(historyOut)

        // Compute extended exact statistics deterministically
        let extendedStats = try FinancialQueryService.computeExtendedStatistics(
            in: context,
            preset: plan.preset,
            customStartISO: plan.customStartISO,
            customEndISO: plan.customEndISO,
            monthYYYYMM: plan.monthYYYYMM,
            categoryNameFilter: plan.categoryFilter,
            paymentMethodFilter: plan.paymentMethod,
            transactionTypeFilter: nil,
            referenceDate: referenceDate,
            calendar: calendar
        )
        let overview = try FinancialQueryService.queryFinancialOverview(in: context, referenceDate: referenceDate, calendar: calendar)
        let analysisReport = try FinancialAnalysisService.analyzeSpendingHistory(in: context, monthsBack: 12, referenceDate: referenceDate, calendar: calendar)

        let effectiveSnapshot = primarySnapshot
        let periodLabel = effectiveSnapshot?.periodLabel ?? "All Recorded History"
        let startISO = effectiveSnapshot?.startISO ?? overview.dateCoverageStartISO ?? FinancialQueryService.isoDayString(referenceDate, calendar: calendar)
        let endISO = effectiveSnapshot?.endISO ?? overview.dateCoverageEndISO ?? FinancialQueryService.isoDayString(referenceDate, calendar: calendar)
        let totalPersonalTx = effectiveSnapshot?.matchingTransactionsCount ?? overview.totalPersonalTransactions
        let expCount = effectiveSnapshot?.expenseCount ?? overview.expenseTransactionCount
        let incCount = effectiveSnapshot?.incomeCount ?? overview.incomeTransactionCount
        let totalIncome = effectiveSnapshot?.totalIncome ?? overview.totalIncome
        let totalExpenses = effectiveSnapshot?.totalExpenses ?? overview.totalExpenses
        let netCashflow = effectiveSnapshot?.netCashflow ?? overview.netCashflow
        let upiExpenses = effectiveSnapshot?.upiExpenses ?? overview.upiExpenses
        let cashExpenses = effectiveSnapshot?.cashExpenses ?? overview.cashExpenses
        let avgDaily = effectiveSnapshot?.averageDailySpending ?? analysisReport.totalPeriodExpenses
        let breakdown = effectiveSnapshot?.categoryBreakdown ?? overview.categoryBreakdown

        let topCategories = breakdown.prefix(5).map {
            AICompleteAnalysisBrief.CategoryHighlight(
                name: $0.name,
                totalSpent: $0.totalSpent,
                sharePercent: $0.percentageOfExpenses,
                count: $0.count
            )
        }
        let recurringBullets = analysisReport.inferredRecurringCharges.prefix(4).map {
            "\($0.label): ~\(INRFormatter.string(from: $0.typicalAmount)) (\($0.occurrenceCount) occurrences)"
        }
        let anomalyBullets = analysisReport.anomalies.prefix(3).map {
            "\($0.categoryName) \($0.dateISO): \(INRFormatter.string(from: $0.amount)) (above typical)"
        }
        let budgets = effectiveSnapshot?.budgetStatuses ?? overview.budgetStatuses
        let exceeded = budgets.filter { $0.alertState == "exceeded" }.map(\.title)
        let warnings = budgets.filter { $0.alertState == "warning_80_percent" }.map(\.title)
        let hasSufficientHistory = expCount >= 3 && analysisReport.hasSufficientHistory
        let sufficiencyNote: String = {
            if totalPersonalTx == 0 {
                return "There are no recorded personal transactions yet."
            }
            if expCount < 3 || !analysisReport.hasSufficientHistory {
                return "Limited history recorded (\(totalPersonalTx) transaction\(totalPersonalTx == 1 ? "" : "s")); observations reflect only recorded entries without extrapolating missing months."
            }
            return analysisReport.dataSufficiencyNote
        }()

        // Build compact grounded evidence block (never raw transaction dump)
        var evidenceLines: [String] = [
            "PERIOD: \(periodLabel) (\(startISO) to \(endISO)) | Total personal tx: \(totalPersonalTx) (\(expCount) expenses, \(incCount) income)",
            "TOTALS: Expenses \(INRFormatter.string(from: totalExpenses)), Income \(INRFormatter.string(from: totalIncome)), Net cashflow \(INRFormatter.string(from: netCashflow)), Average expense \(INRFormatter.string(from: extendedStats.averageExpense))" + (extendedStats.medianExpense.map { ", Median \(INRFormatter.string(from: $0))" } ?? ""),
            "PAYMENTS: UPI \(INRFormatter.string(from: upiExpenses)) (\(extendedStats.upiExpenseCount) exp) | Cash \(INRFormatter.string(from: cashExpenses)) (\(extendedStats.cashExpenseCount) exp)"
        ]
        if let maxTx = extendedStats.largestExpense {
            evidenceLines.append("LARGEST_EXPENSE: \(maxTx.amountFormatted) in \(maxTx.categoryName) on \(maxTx.dateISO) (\(maxTx.paymentMethod), note: \(maxTx.sanitizedNote))")
        }
        if !topCategories.isEmpty {
            let catStr = topCategories.map { "\($0.name): \(INRFormatter.string(from: $0.totalSpent)) (\($0.sharePercent)%)" }.joined(separator: "; ")
            evidenceLines.append("TOP_CATEGORIES: \(catStr)")
        }
        if analysisReport.weekdayTotalSpend > .zero || analysisReport.weekendTotalSpend > .zero {
            evidenceLines.append("RHYTHM: Weekday avg \(INRFormatter.string(from: analysisReport.weekdayAverageSpendPerTx))/tx vs Weekend avg \(INRFormatter.string(from: analysisReport.weekendAverageSpendPerTx))/tx")
        }
        if !exceeded.isEmpty {
            evidenceLines.append("EXCEEDED_BUDGETS: \(exceeded.joined(separator: ", "))")
        }
        if !warningBudgetTitlesText(warnings).isEmpty {
            evidenceLines.append("NEAR_LIMIT_BUDGETS: \(warnings.joined(separator: ", "))")
        }
        if !recurringBullets.isEmpty {
            evidenceLines.append("RECURRING_CANDIDATES: \(recurringBullets.joined(separator: "; "))")
        }
        evidenceLines.append("SUFFICIENCY: \(sufficiencyNote)")

        // Deterministic grounded narrative fallback (used when LLM synthesis fails or is unavailable)
        let deterministicNarrative = buildDeterministicAnalysisNarrative(
            periodLabel: periodLabel,
            startISO: startISO,
            endISO: endISO,
            totalPersonalTransactions: totalPersonalTx,
            expenseCount: expCount,
            incomeCount: incCount,
            totalIncome: totalIncome,
            totalExpenses: totalExpenses,
            netCashflow: netCashflow,
            averageExpense: extendedStats.averageExpense,
            medianExpense: extendedStats.medianExpense,
            upiExpenses: upiExpenses,
            cashExpenses: cashExpenses,
            largestExpense: extendedStats.largestExpense,
            topCategories: topCategories,
            exceededBudgets: exceeded,
            warningBudgets: warnings,
            recurring: recurringBullets,
            weekdayAvg: analysisReport.weekdayAverageSpendPerTx,
            weekendAvg: analysisReport.weekendAverageSpendPerTx,
            sufficiencyNote: sufficiencyNote
        )

        let brief = AICompleteAnalysisBrief(
            periodLabel: periodLabel,
            startISO: startISO,
            endISO: endISO,
            totalPersonalTransactions: totalPersonalTx,
            expenseCount: expCount,
            incomeCount: incCount,
            totalIncome: totalIncome,
            totalExpenses: totalExpenses,
            netCashflow: netCashflow,
            averageDailySpending: avgDaily,
            averageExpense: extendedStats.averageExpense,
            medianExpense: extendedStats.medianExpense,
            upiExpenses: upiExpenses,
            cashExpenses: cashExpenses,
            upiExpenseCount: extendedStats.upiExpenseCount,
            cashExpenseCount: extendedStats.cashExpenseCount,
            largestExpense: extendedStats.largestExpense,
            topCategories: topCategories,
            recurringCandidateSummary: recurringBullets,
            anomalySummary: anomalyBullets,
            exceededBudgetTitles: exceeded,
            warningBudgetTitles: warnings,
            weekdayAveragePerTx: analysisReport.weekdayAverageSpendPerTx,
            weekendAveragePerTx: analysisReport.weekendAverageSpendPerTx,
            friendOwedToUser: overview.friendSummary.totalOwedToUser,
            friendUserOwes: overview.friendSummary.totalUserOwes,
            hasSufficientHistory: hasSufficientHistory,
            dataSufficiencyNote: sufficiencyNote,
            evidencePromptBlock: evidenceLines.joined(separator: "\n"),
            deterministicNarrative: deterministicNarrative
        )

        return (brief, outputs, effectiveSnapshot)
    }

    // MARK: - Direct Native Execution (Priority 2 Exact Facts)

    static func executeSemanticQuery(
        plan: AISemanticQueryPlan,
        priorConversation: AIConversation,
        in context: ModelContext,
        privacy: AIPrivacySettings,
        isAppLocked: Bool,
        referenceDate: Date = .now,
        calendar: Calendar = .current
    ) throws -> (message: AIChatMessage, updatedMemory: AIConversationMemorySummary, chart: AIChartSpec?, snapshot: AIFinancialSnapshotQueryResult?) {
        var memory = priorConversation.memory

        // 1. Friend ledger queries (never mixed with personal cashflow)
        if plan.operation == .friendBalances || plan.operation == .outstandingPayments {
            let output = AIToolRegistry.execute(
                call: AIToolCallPayload(name: "query_friends", arguments: [:]),
                in: context,
                privacy: privacy,
                isAppLocked: isAppLocked,
                referenceDate: referenceDate
            )
            let friends = try FinancialQueryService.friendDetails(in: context)
            let unsettled = friends.filter { $0.netBalance != .zero }
            let text: String
            if unsettled.isEmpty {
                text = "All friend balances are currently settled (₹0 pending)."
            } else {
                let lines = unsettled.prefix(8).map { item in
                    item.statusLabel == "owes_you"
                        ? "- **\(item.name)**: owes you \(item.formattedAmount)"
                        : "- **\(item.name)**: you owe \(item.formattedAmount)"
                }
                text = "Outstanding friend ledger balances:\n" + lines.joined(separator: "\n")
            }
            var msg = AIChatMessage(
                role: .assistant,
                content: text,
                toolCalls: [output.toolRecord],
                usedFinancialData: true
            )
            msg.turnStatus = .completed
            memory.activeOperationRaw = plan.operation.rawValue
            return (msg, memory, nil, nil)
        }

        // 2. Period comparison ("Compare both", "Compare this month and last month", Reports period comparisons)
        if plan.operation == .periodComparison {
            if let s = plan.customStartISO, let e = plan.customEndISO,
               let startDate = FinancialQueryService.parseISODate(s, calendar: calendar),
               let endDate = FinancialQueryService.parseISODate(e, calendar: calendar) {
                let primaryRange = LedgerCalculator.dateRange(
                    for: .custom,
                    anchorDate: startDate,
                    customStart: startDate,
                    customEnd: endDate,
                    calendar: calendar
                )
                let prevEnd = calendar.date(byAdding: .day, value: -1, to: primaryRange.start) ?? primaryRange.start
                let prevStart = calendar.date(byAdding: .day, value: -(primaryRange.dayCount - 1), to: prevEnd) ?? prevEnd
                let prevStartISO = FinancialQueryService.isoDayString(prevStart, calendar: calendar)
                let prevEndISO = FinancialQueryService.isoDayString(prevEnd, calendar: calendar)

                var pArgs: [String: AnyCodableValue] = [
                    "period": .string("custom"),
                    "start_iso": .string(s),
                    "end_iso": .string(e),
                    "transaction_type": .string("expense")
                ]
                if let cat = plan.categoryFilter { pArgs["category"] = .string(cat) }
                let pOut = AIToolRegistry.execute(
                    call: AIToolCallPayload(name: "query_financial_summary", arguments: pArgs),
                    in: context,
                    privacy: privacy,
                    isAppLocked: isAppLocked,
                    referenceDate: referenceDate
                )
                var cArgs: [String: AnyCodableValue] = [
                    "period": .string("custom"),
                    "start_iso": .string(prevStartISO),
                    "end_iso": .string(prevEndISO),
                    "transaction_type": .string("expense")
                ]
                if let cat = plan.categoryFilter { cArgs["category"] = .string(cat) }
                let cOut = AIToolRegistry.execute(
                    call: AIToolCallPayload(name: "query_financial_summary", arguments: cArgs),
                    in: context,
                    privacy: privacy,
                    isAppLocked: isAppLocked,
                    referenceDate: referenceDate
                )
                let pSnap = pOut.snapshotResult
                let cSnap = cOut.snapshotResult
                let pExp = pSnap?.totalExpenses ?? .zero
                let cExp = cSnap?.totalExpenses ?? .zero
                let delta = pExp - cExp
                let absDiff = FinancialQueryService.absDecimal(delta)
                let dir = delta > .zero ? "more than" : (delta < .zero ? "less than" : "equal to")
                let pctNote: String = {
                    guard cExp > .zero else { return "" }
                    let pct = LedgerCalculator.roundDecimal((delta * Decimal(100)) / cExp, scale: 1)
                    return " (\(pct > .zero ? "+" : "")\(pct)%)"
                }()
                let catTag = plan.categoryFilter.map { " for **\($0)**" } ?? ""
                let text = "Spending\(catTag) from **\(s) to \(e)** was **\(INRFormatter.string(from: pExp))** versus **\(INRFormatter.string(from: cExp))** in the previous equivalent window (\(prevStartISO) to \(prevEndISO)) — \(INRFormatter.string(from: absDiff)) \(dir) the prior period\(pctNote)."
                var msg = AIChatMessage(
                    role: .assistant,
                    content: text,
                    toolCalls: [pOut.toolRecord, cOut.toolRecord],
                    summaryCards: [pOut.summaryCard, cOut.summaryCard].compactMap { $0 },
                    usedFinancialData: true
                )
                msg.turnStatus = .completed
                memory.activeOperationRaw = plan.operation.rawValue
                memory.activeStartISO = s
                memory.activeEndISO = e
                return (msg, memory, nil, pSnap)
            }

            let p1 = plan.comparisonPrimaryPreset ?? .thisMonth
            let p2 = plan.comparisonSecondaryPreset ?? .lastMonth
            var args: [String: AnyCodableValue] = [
                "primary_period": .string(p1.rawValue),
                "comparison_period": .string(p2.rawValue)
            ]
            if let m1 = plan.comparisonPrimaryMonth { args["primary_month_yyyy_mm"] = .string(m1) }
            if let m2 = plan.comparisonSecondaryMonth { args["comparison_month_yyyy_mm"] = .string(m2) }

            let compOut = AIToolRegistry.execute(
                call: AIToolCallPayload(name: "compare_periods", arguments: args),
                in: context,
                privacy: privacy,
                isAppLocked: isAppLocked,
                referenceDate: referenceDate
            )
            let comp = try FinancialQueryService.comparePeriods(
                in: context,
                primaryPreset: p1,
                comparisonPreset: p2,
                primaryMonthYYYYMM: plan.comparisonPrimaryMonth,
                comparisonMonthYYYYMM: plan.comparisonSecondaryMonth,
                referenceDate: referenceDate,
                calendar: calendar
            )

            var toolCalls = [compOut.toolRecord]
            var chart: AIChartSpec?
            var summaryCards: [AIFinancialSummaryCardData] = []
            if let card = compOut.summaryCard { summaryCards.append(card) }

            if plan.wantsChart {
                let chartOut = AIToolRegistry.execute(
                    call: AIToolCallPayload(name: "generate_chart", arguments: [
                        "chart_kind": .string("period_comparison"),
                        "period": .string(p1.rawValue),
                        "comparison_period": .string(p2.rawValue)
                    ]),
                    in: context,
                    privacy: privacy,
                    isAppLocked: isAppLocked,
                    referenceDate: referenceDate
                )
                toolCalls.append(chartOut.toolRecord)
                chart = chartOut.chartSpec
            }

            let text: String
            if let category = plan.categoryFilter {
                let snapPrimary = try FinancialQueryService.queryFinancialSummary(
                    in: context, preset: p1, monthYYYYMM: plan.comparisonPrimaryMonth,
                    categoryNameFilter: category, transactionTypeFilter: .expense,
                    referenceDate: referenceDate, calendar: calendar
                )
                let snapSecondary = try FinancialQueryService.queryFinancialSummary(
                    in: context, preset: p2, monthYYYYMM: plan.comparisonSecondaryMonth,
                    categoryNameFilter: category, transactionTypeFilter: .expense,
                    referenceDate: referenceDate, calendar: calendar
                )
                let diff = snapPrimary.totalExpenses - snapSecondary.totalExpenses
                let dir = diff > .zero ? "more" : (diff < .zero ? "less" : "the same amount")
                let absDiffStr = INRFormatter.string(from: FinancialQueryService.absDecimal(diff))
                if diff == .zero {
                    text = "**\(category)** spending was \(INRFormatter.string(from: snapPrimary.totalExpenses)) in both **\(snapPrimary.periodLabel)** and **\(snapSecondary.periodLabel)**."
                } else {
                    text = "**\(category)** spending was \(INRFormatter.string(from: snapPrimary.totalExpenses)) in **\(snapPrimary.periodLabel)** versus \(INRFormatter.string(from: snapSecondary.totalExpenses)) in **\(snapSecondary.periodLabel)** (\(absDiffStr) \(dir))."
                }
            } else {
                let diffStr = INRFormatter.string(from: FinancialQueryService.absDecimal(comp.expenseDelta))
                let direction = comp.expenseDelta > .zero ? "higher than" : (comp.expenseDelta < .zero ? "lower than" : "the same as")
                let pctNote = comp.expenseDeltaPercent.map { " (\($0 > .zero ? "+" : "")\($0)%)" } ?? ""
                if comp.comparisonExpenses == .zero && comp.primaryExpenses == .zero {
                    text = "No personal expenses are recorded in **\(comp.primaryLabel)** or **\(comp.comparisonLabel)**."
                } else {
                    text = "**\(comp.primaryLabel)** personal expenses were **\(INRFormatter.string(from: comp.primaryExpenses))** vs **\(INRFormatter.string(from: comp.comparisonExpenses))** in **\(comp.comparisonLabel)** — \(diffStr) \(direction) the comparison period\(pctNote)."
                }
            }

            var msg = AIChatMessage(
                role: .assistant,
                content: text,
                toolCalls: toolCalls,
                summaryCards: summaryCards,
                charts: chart.map { [$0] } ?? [],
                usedFinancialData: true
            )
            msg.turnStatus = .completed
            memory.activeOperationRaw = plan.operation.rawValue
            return (msg, memory, chart, nil)
        }

        // 3. Build summary arguments cleanly (never set conflicting period + month_yyyy_mm simultaneously)
        var args = buildPeriodArguments(
            preset: plan.preset,
            monthYYYYMM: plan.monthYYYYMM,
            startISO: plan.customStartISO,
            endISO: plan.customEndISO
        )
        if let cat = plan.categoryFilter { args["category"] = .string(cat) }
        if let kw = plan.merchantKeyword { args["keyword"] = .string(kw) }
        if let pm = plan.paymentMethod { args["payment_method"] = .string(pm.rawValue) }
        if let txType = plan.transactionType { args["transaction_type"] = .string(txType.rawValue) }
        if plan.sortByLargest { args["sort_by_largest"] = .bool(true) }
        if plan.includeZeroCategories { args["include_zero_categories"] = .bool(true) }
        args["limit"] = .number(Double(plan.limit))

        let summaryOut = AIToolRegistry.execute(
            call: AIToolCallPayload(name: "query_financial_summary", arguments: args),
            in: context,
            privacy: privacy,
            isAppLocked: isAppLocked,
            includeTransactionListCard: plan.wantsList || plan.operation == .largestExpense || plan.operation == .merchantSpending,
            referenceDate: referenceDate
        )
        let result = try requireSnapshot(from: summaryOut)
        let extended = try FinancialQueryService.computeExtendedStatistics(
            in: context,
            preset: plan.preset,
            customStartISO: plan.customStartISO,
            customEndISO: plan.customEndISO,
            monthYYYYMM: plan.monthYYYYMM,
            categoryNameFilter: plan.categoryFilter,
            paymentMethodFilter: plan.paymentMethod,
            transactionTypeFilter: plan.transactionType,
            searchKeyword: plan.merchantKeyword,
            referenceDate: referenceDate,
            calendar: calendar
        )

        var toolCalls = [summaryOut.toolRecord]
        var cards = summaryOut.summaryCard.map { [$0] } ?? []
        let lists = summaryOut.transactionListCard.map { [$0] } ?? []
        var charts: [AIChartSpec] = []

        if plan.wantsChart && result.totalExpenses > .zero {
            var chartArgs = args
            chartArgs["chart_kind"] = .string(plan.operation == .budgetUsage ? "budget_usage" : "category_breakdown")
            chartArgs["style"] = .string(plan.preferredChartKind.rawValue)
            let chartOut = AIToolRegistry.execute(
                call: AIToolCallPayload(name: "generate_chart", arguments: chartArgs),
                in: context,
                privacy: privacy,
                isAppLocked: isAppLocked,
                authoritativeSnapshot: result,
                referenceDate: referenceDate
            )
            toolCalls.append(chartOut.toolRecord)
            if let c = chartOut.chartSpec { charts.append(c) }
        }

        // Compose direct, concise, accurate answer grounded strictly in `result` & `extended`
        let answerText: String
        switch plan.operation {
        case .largestExpense:
            if let top = extended.largestExpense {
                let notePart = top.sanitizedNote == "(No note)" ? "" : " — \"\(top.sanitizedNote)\""
                answerText = "Your largest personal expense in **\(result.periodLabel)** was **\(top.amountFormatted)** in **\(top.categoryName)** on \(top.dateISO) via \(top.paymentMethod)\(notePart)."
                memory.lastLargestExpenseAmount = top.amount
                memory.lastLargestExpenseNote = top.sanitizedNote
                memory.activeCategoryName = top.categoryName
                cards = [AIFinancialSummaryCardData(
                    sourceResultID: result.resultID,
                    title: "Largest Expense",
                    periodLabel: result.periodLabel,
                    metrics: [
                        AIMetricItem(label: "Largest Amount", valueText: top.amountFormatted, tone: .negative),
                        AIMetricItem(label: "Category", valueText: top.categoryName, tone: .neutral),
                        AIMetricItem(label: "Date & Method", valueText: "\(top.dateISO) • \(top.paymentMethod)", tone: .neutral)
                    ],
                    footnote: "Total personal spending across \(result.periodLabel) is \(INRFormatter.string(from: result.totalExpenses)) (\(extended.expenseCount) expenses)."
                )]
            } else {
                answerText = "There are no recorded personal expenses in **\(result.periodLabel)**."
            }

        case .smallestExpense:
            if let smallest = extended.smallestExpense {
                let notePart = smallest.sanitizedNote == "(No note)" ? "" : " — \"\(smallest.sanitizedNote)\""
                answerText = "Your smallest personal expense in **\(result.periodLabel)** was **\(smallest.amountFormatted)** in **\(smallest.categoryName)** on \(smallest.dateISO) via \(smallest.paymentMethod)\(notePart)."
            } else {
                answerText = "There are no recorded personal expenses in **\(result.periodLabel)**."
            }

        case .averageSpending:
            if extended.expenseCount == 0 {
                answerText = "No personal expenses are recorded in **\(result.periodLabel)**."
            } else {
                let medianNote = extended.medianExpense.map { " Median per expense: **\(INRFormatter.string(from: $0))**." } ?? ""
                answerText = "In **\(result.periodLabel)**, your average personal expense per transaction is **\(INRFormatter.string(from: extended.averageExpense))** (daily average **\(INRFormatter.string(from: result.averageDailySpending))**) across \(extended.expenseCount) expenses totaling \(INRFormatter.string(from: result.totalExpenses)).\(medianNote)"
            }

        case .medianSpending:
            if let median = extended.medianExpense {
                answerText = "Your median personal expense in **\(result.periodLabel)** is **\(INRFormatter.string(from: median))** across \(extended.expenseCount) recorded expenses (mean: \(INRFormatter.string(from: extended.averageExpense)))."
            } else {
                answerText = "No personal expenses are recorded in **\(result.periodLabel)** to compute a median."
            }

        case .categoryBreakdown, .highestCategories:
            if result.categoryBreakdown.isEmpty || result.totalExpenses == .zero {
                answerText = "No personal spending is recorded in **\(result.periodLabel)**."
            } else {
                let lines = result.categoryBreakdown.prefix(8).map { item in
                    "- **\(item.name)**: \(INRFormatter.string(from: item.totalSpent)) (\(item.percentageOfExpenses)%, \(item.count) tx)"
                }
                answerText = "Spending by category in **\(result.periodLabel)** (total **\(INRFormatter.string(from: result.totalExpenses))**):\n" + lines.joined(separator: "\n")
            }

        case .categoryTotal:
            let catLabel = plan.categoryFilter ?? "that category"
            let pmNote = plan.paymentMethod.map { " via \($0.displayName)" } ?? ""
            if plan.transactionType == .income {
                answerText = "Personal income in **\(catLabel)**\(pmNote) for **\(result.periodLabel)** was **\(INRFormatter.string(from: result.totalIncome))** across \(result.incomeCount) matching transaction\(result.incomeCount == 1 ? "" : "s")."
            } else {
                answerText = "You spent **\(INRFormatter.string(from: result.totalExpenses))** on **\(catLabel)**\(pmNote) in **\(result.periodLabel)** across \(result.expenseCount) expense\(result.expenseCount == 1 ? "" : "s")."
                cards = [AIFinancialSummaryCardData(
                    sourceResultID: result.resultID,
                    title: "\(catLabel) Spending",
                    periodLabel: result.periodLabel,
                    metrics: [
                        AIMetricItem(label: "Category Total", valueText: INRFormatter.string(from: result.totalExpenses), tone: .negative),
                        AIMetricItem(label: "Expenses", valueText: "\(result.expenseCount)", tone: .neutral)
                    ],
                    footnote: "Filtered strictly to \(catLabel) within \(result.periodLabel)."
                )]
            }

        case .paymentComparison:
            if result.totalExpenses == .zero {
                answerText = "No personal expenses are recorded in **\(result.periodLabel)**."
            } else {
                let upiPct = LedgerCalculator.roundDecimal((result.upiExpenses * Decimal(100)) / result.totalExpenses, scale: 1)
                let cashPct = LedgerCalculator.roundDecimal((result.cashExpenses * Decimal(100)) / result.totalExpenses, scale: 1)
                let higher = result.upiExpenses > result.cashExpenses ? "UPI" : (result.cashExpenses > result.upiExpenses ? "Cash" : "Both methods equally")
                answerText = "Payment method breakdown in **\(result.periodLabel)** (**\(higher)** highest):\n- **UPI**: \(INRFormatter.string(from: result.upiExpenses)) (\(upiPct)%, \(extended.upiExpenseCount) expenses)\n- **Cash**: \(INRFormatter.string(from: result.cashExpenses)) (\(cashPct)%, \(extended.cashExpenseCount) expenses)"
            }

        case .merchantSpending:
            let kwLabel = plan.merchantKeyword ?? "matching records"
            if result.matchingTransactionsCount == 0 {
                answerText = "No personal expenses matching \"\(kwLabel)\" were found in **\(result.periodLabel)** (₹0)."
            } else {
                answerText = "You spent **\(INRFormatter.string(from: result.totalExpenses))** on **\(kwLabel)** in **\(result.periodLabel)** across \(result.matchingTransactionsCount) matching transaction\(result.matchingTransactionsCount == 1 ? "" : "s")."
            }

        case .transactionCount:
            let qualifier = [plan.categoryFilter, plan.paymentMethod?.displayName].compactMap { $0 }.joined(separator: " ")
            let label = qualifier.isEmpty ? "personal" : qualifier
            answerText = "Found **\(result.matchingTransactionsCount) matching transactions** (\(label)) in **\(result.periodLabel)** totaling \(INRFormatter.string(from: result.totalExpenses)) expenses and \(INRFormatter.string(from: result.totalIncome)) income."

        case .budgetUsage:
            if result.budgetStatuses.isEmpty {
                answerText = "No monthly budgets are configured for **\(result.budgetPeriodMonthISO ?? result.periodLabel)**."
            } else {
                let lines = result.budgetStatuses.map { item in
                    "- **\(item.title)**: \(INRFormatter.string(from: item.spent)) / \(INRFormatter.string(from: item.limit)) (\(item.usagePercentage)% used, \(INRFormatter.string(from: item.remaining)) remaining)"
                }
                answerText = "Budget progress for **\(result.budgetPeriodMonthISO ?? result.periodLabel)**:\n" + lines.joined(separator: "\n")
            }

        case .netCashflow:
            let signPrefix = result.netCashflow >= .zero ? "" : "-"
            let absNet = FinancialQueryService.absDecimal(result.netCashflow)
            answerText = "Recorded net cashflow for **\(result.periodLabel)** is **\(signPrefix)\(INRFormatter.string(from: absNet))** (\(INRFormatter.string(from: result.totalIncome)) income − \(INRFormatter.string(from: result.totalExpenses)) personal expenses). This reflects recorded transactions, not an external bank balance."

        default:
            answerText = "Personal summary for **\(result.periodLabel)**: **\(INRFormatter.string(from: result.totalExpenses))** spent across \(result.expenseCount) expenses, **\(INRFormatter.string(from: result.totalIncome))** income, net cashflow \(INRFormatter.string(from: result.netCashflow))."
        }

        // Update isolated per-conversation memory for contextual follow-ups
        let newStart = result.startISO
        let newEnd = result.endISO
        let didPeriodShift = memory.activeStartISO != nil && (memory.activeStartISO != newStart || memory.activeEndISO != newEnd)
        if didPeriodShift {
            memory.previousStartISO = memory.activeStartISO
            memory.previousEndISO = memory.activeEndISO
            memory.previousPeriodPresetRaw = memory.activePeriodPresetRaw
            memory.previousMonthISO = memory.activeMonthISO
        }
        memory.activePeriodPresetRaw = plan.preset.rawValue
        memory.activeStartISO = newStart
        memory.activeEndISO = newEnd
        memory.activeMonthISO = result.budgetPeriodMonthISO ?? String(result.startISO.prefix(7))
        if plan.operation != .largestExpense {
            memory.activeCategoryName = plan.categoryFilter
        }
        memory.activePaymentMethodRaw = plan.paymentMethod?.rawValue
        memory.activeTransactionTypeRaw = plan.transactionType?.rawValue
        memory.activeOperationRaw = plan.operation.rawValue

        var msg = AIChatMessage(
            role: .assistant,
            content: answerText,
            toolCalls: toolCalls,
            summaryCards: cards,
            charts: charts,
            transactionLists: lists,
            usedFinancialData: true
        )
        msg.verifiedScope = result.queryScope
        msg.turnStatus = .completed
        return (msg, memory, charts.first, result)
    }

    // MARK: - Helpers

    private static func buildDeterministicAnalysisNarrative(
        periodLabel: String,
        startISO: String,
        endISO: String,
        totalPersonalTransactions: Int,
        expenseCount: Int,
        incomeCount: Int,
        totalIncome: Decimal,
        totalExpenses: Decimal,
        netCashflow: Decimal,
        averageExpense: Decimal,
        medianExpense: Decimal?,
        upiExpenses: Decimal,
        cashExpenses: Decimal,
        largestExpense: AITransactionSnippet?,
        topCategories: [AICompleteAnalysisBrief.CategoryHighlight],
        exceededBudgets: [String],
        warningBudgets: [String],
        recurring: [String],
        weekdayAvg: Decimal,
        weekendAvg: Decimal,
        sufficiencyNote: String
    ) -> String {
        if totalPersonalTransactions == 0 {
            return "You have no recorded personal transactions yet for \(periodLabel). Add a few expenses or income entries first, and I can identify top categories, payment patterns, and savings opportunities."
        }

        var lines: [String] = []
        lines.append("Across **\(periodLabel)** (\(startISO) to \(endISO)), you recorded **\(INRFormatter.string(from: totalExpenses))** in personal expenses (\(expenseCount) entries) and **\(INRFormatter.string(from: totalIncome))** in income (\(incomeCount) entries), for a net recorded cashflow of **\(INRFormatter.string(from: netCashflow))**.")

        if let top = topCategories.first {
            lines.append("**Top category:** **\(top.name)** accounts for **\(INRFormatter.string(from: top.totalSpent))** (\(top.sharePercent)% of expenses across \(top.count) transaction\(top.count == 1 ? "" : "s")).")
        }
        if let maxTx = largestExpense {
            let medianText = medianExpense.map { " vs median \(INRFormatter.string(from: $0))" } ?? ""
            lines.append("**Largest expense & typical ticket:** Single largest expense was **\(maxTx.amountFormatted)** (\(maxTx.categoryName) on \(maxTx.dateISO)); average expense is \(INRFormatter.string(from: averageExpense))\(medianText).")
        }
        if upiExpenses > .zero || cashExpenses > .zero {
            lines.append("**Payment mix:** UPI \(INRFormatter.string(from: upiExpenses)) vs Cash \(INRFormatter.string(from: cashExpenses)).")
        }
        if weekendAvg > weekdayAvg && weekendAvg > .zero && weekdayAvg > .zero {
            lines.append("**Habit focus:** Weekend expenses average \(INRFormatter.string(from: weekendAvg)) per transaction compared to \(INRFormatter.string(from: weekdayAvg)) on weekdays—planning weekend discretionary caps could offer quick savings.")
        } else if let top = topCategories.first, top.sharePercent >= 40 {
            lines.append("**Habit focus:** Because **\(top.name)** represents \(top.sharePercent)% of your spending, setting or tightening a monthly limit on \(top.name) will have the largest impact.")
        }
        if !exceededBudgets.isEmpty {
            lines.append("**Budgets over limit:** \(exceededBudgets.joined(separator: ", ")).")
        } else if !warningBudgets.isEmpty {
            lines.append("**Budgets near 80%+:** \(warningBudgets.joined(separator: ", ")).")
        }
        if !recurring.isEmpty {
            lines.append("**Recurring candidates:** \(recurring.joined(separator: "; ")).")
        }
        if expenseCount < 3 {
            lines.append("Note: \(sufficiencyNote)")
        }
        return lines.joined(separator: "\n\n")
    }

    private static func warningBudgetTitlesText(_ list: [String]) -> String {
        list.joined(separator: ", ")
    }

    private struct ResolvedPeriod {
        let preset: AIQueryPeriodPreset
        let monthYYYYMM: String?
        let startISO: String?
        let endISO: String?
        let hasExplicitPeriod: Bool
    }

    private static func resolvePeriod(
        in lower: String,
        conversation: AIConversation,
        referenceDate: Date,
        calendar: Calendar
    ) -> ResolvedPeriod {
        // Explicit custom range "YYYY-MM-DD to YYYY-MM-DD" (e.g., passed from Reports context)
        let isoRangePattern = #"(20\d{2}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01]))\s+(?:to|through|until|\-)\s+(20\d{2}-(?:0[1-9]|1[0-2])-(?:0[1-9]|[12]\d|3[01]))"#
        if let regex = try? NSRegularExpression(pattern: isoRangePattern),
           let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
           let sRange = Range(match.range(at: 1), in: lower),
           let eRange = Range(match.range(at: 2), in: lower) {
            let s = String(lower[sRange])
            let e = String(lower[eRange])
            return ResolvedPeriod(preset: .custom, monthYYYYMM: nil, startISO: min(s, e), endISO: max(s, e), hasExplicitPeriod: true)
        }

        let natural = FinancialQueryService.resolveNaturalDateExpression(
            in: lower,
            referenceDate: referenceDate,
            calendar: calendar
        )
        if case .resolved(let window, let preset) = natural {
            return ResolvedPeriod(
                preset: preset,
                monthYYYYMM: nil,
                startISO: preset == .custom ? FinancialQueryService.isoDayString(window.start, calendar: calendar) : nil,
                endISO: preset == .custom ? FinancialQueryService.isoDayString(window.displayEnd, calendar: calendar) : nil,
                hasExplicitPeriod: true
            )
        }

        if lower.range(of: #"\b(?:last\s+30\s+days|past\s+30\s+days)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .last30Days, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:last\s+3\s+months|past\s+3\s+months)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .last3Months, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:last\s+6\s+months|past\s+6\s+months|last\s+six\s+months)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .last6Months, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:ever|all\s+time|all\s+records|all\s+history)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .allTime, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:today|aaj)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .today, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\byesterday\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .yesterday, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:this week)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .thisWeek, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:last week)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .lastWeek, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:last month|previous month)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .lastMonth, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if lower.range(of: #"\b(?:this month|current month|iss mahine|this mahina)\b"#, options: .regularExpression) != nil {
            return ResolvedPeriod(preset: .thisMonth, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: true)
        }
        if let inheritedRaw = conversation.memory.activePeriodPresetRaw,
           let inherited = AIQueryPeriodPreset(rawValue: inheritedRaw) {
            return ResolvedPeriod(
                preset: inherited,
                monthYYYYMM: conversation.memory.activeMonthISO,
                startISO: inherited == .custom ? conversation.memory.activeStartISO : nil,
                endISO: inherited == .custom ? conversation.memory.activeEndISO : nil,
                hasExplicitPeriod: false
            )
        }
        if let monthISO = conversation.memory.activeMonthISO, !monthISO.isEmpty {
            return ResolvedPeriod(
                preset: .custom,
                monthYYYYMM: monthISO,
                startISO: nil,
                endISO: nil,
                hasExplicitPeriod: false
            )
        }
        return ResolvedPeriod(preset: .thisMonth, monthYYYYMM: nil, startISO: nil, endISO: nil, hasExplicitPeriod: false)
    }

    private static func buildPeriodArguments(
        preset: AIQueryPeriodPreset,
        monthYYYYMM: String?,
        startISO: String?,
        endISO: String?
    ) -> [String: AnyCodableValue] {
        if let s = startISO, let e = endISO {
            return [
                "period": .string("custom"),
                "start_iso": .string(s),
                "end_iso": .string(e)
            ]
        }
        if let monthYYYYMM, !monthYYYYMM.isEmpty {
            return ["month_yyyy_mm": .string(monthYYYYMM)]
        }
        return ["period": .string(preset.rawValue)]
    }

    static func matchCategory(in lower: String, categories: [Category]) -> String? {
        // Exact full category names or leading words from SwiftData categories
        for cat in categories {
            let cleanName = cat.name.lowercased()
            if lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: cleanName) + #"\b"#, options: .regularExpression) != nil {
                return cat.name
            }
            let firstWord = cleanName.split(whereSeparator: { !$0.isLetter }).first.map(String.init) ?? ""
            if firstWord.count >= 4,
               lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: firstWord) + #"\b"#, options: .regularExpression) != nil {
                return cat.name
            }
        }
        // Friendly synonym resolution mapped onto installed PocketTrack categories
        let synonyms: [(pattern: String, targetPrefix: String)] = [
            (#"\b(?:food|dining|meal|meals|lunch|dinner|breakfast|snacks?|coffee|restaurant)\b"#, "Food"),
            (#"\b(?:grocer(?:y|ies)|supermarket|vegetables?)\b"#, "Groceries"),
            (#"\b(?:transport|commute|cab|taxi|auto|bus|metro|fuel|petrol)\b"#, "Transport"),
            (#"\b(?:bill|bills|utilities|electricity|internet|wifi|recharge|mobile)\b"#, "Bills"),
            (#"\b(?:shopping|clothes|apparel)\b"#, "Shopping"),
            (#"\b(?:health|medical|medicine|doctor|pharmacy)\b"#, "Health"),
            (#"\b(?:entertainment|movies?|gaming|streaming)\b"#, "Entertainment"),
            (#"\b(?:rent|housing)\b"#, "Rent")
        ]
        for (pattern, prefix) in synonyms where lower.range(of: pattern, options: .regularExpression) != nil {
            if let hit = categories.first(where: { $0.name.localizedCaseInsensitiveContains(prefix) }) {
                return hit.name
            }
        }
        return nil
    }

    private static func extractMerchantKeyword(from lower: String, matchedCategory: String?) -> String? {
        guard matchedCategory == nil else { return nil }
        let pattern = #"\b(?:at|on|for|from)\s+([a-z0-9][a-z0-9&'.-]{1,24})(?:\s+(?:this|last|in|over|during|today|yesterday)\b|[?.!]*$)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: lower, range: NSRange(lower.startIndex..., in: lower)),
              let range = Range(match.range(at: 1), in: lower) else {
            return nil
        }
        let candidate = String(lower[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        let stopWords: Set<String> = [
            "spending", "expenses", "expense", "income", "money", "transactions", "transaction",
            "upi", "cash", "today", "yesterday", "month", "week", "year", "all", "records", "category"
        ]
        guard !stopWords.contains(candidate), candidate.count >= 2 else { return nil }
        return candidate.prefix(1).uppercased() + candidate.dropFirst()
    }

    private static func requireSnapshot(from output: AIToolExecutionOutput) throws -> AIFinancialSnapshotQueryResult {
        if let snap = output.snapshotResult {
            return snap
        }
        throw LocalLLMError.classifiedFailure(.missingFinancialEvidence, promptTokens: nil, contextCapacity: nil)
    }
}
