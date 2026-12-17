//
//  AIAgentTypes.swift
//  PocketTrack
//
//  Immutable domain types for offline conversations, verified tool results,
//  charts, plans with editable assumptions, forecasts, durable action drafts,
//  and live context usage telemetry.
//

import Foundation

nonisolated enum AIExecutionMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto = "auto"
    case chat = "chat"
    case agent = "agent"
    case analysis = "analysis"
    case planning = "planning"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .chat: return "Chat"
        case .agent: return "Data & Actions"
        case .analysis: return "Deep Analysis"
        case .planning: return "Financial Plan"
        }
    }

    var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .chat: return "Chat"
        case .agent: return "Agent"
        case .analysis: return "Analyze"
        case .planning: return "Plan"
        }
    }
}

nonisolated struct AIPrivacySettings: Codable, Equatable, Sendable {
    var allowFinancialDataAccess: Bool = true
    var allowDraftPreparation: Bool = true
    var requireAppUnlockForAI: Bool = true
    var excludeAIChatsFromCloudBackup: Bool = true
    var defaultEphemeralMode: Bool = false
    var saveConversationSummaries: Bool = true
    var dismissKeyboardOnSend: Bool = true

    static let `default` = AIPrivacySettings()

    init(
        allowFinancialDataAccess: Bool = true,
        allowDraftPreparation: Bool = true,
        requireAppUnlockForAI: Bool = true,
        excludeAIChatsFromCloudBackup: Bool = true,
        defaultEphemeralMode: Bool = false,
        saveConversationSummaries: Bool = true,
        dismissKeyboardOnSend: Bool = true
    ) {
        self.allowFinancialDataAccess = allowFinancialDataAccess
        self.allowDraftPreparation = allowDraftPreparation
        self.requireAppUnlockForAI = requireAppUnlockForAI
        self.excludeAIChatsFromCloudBackup = excludeAIChatsFromCloudBackup
        self.defaultEphemeralMode = defaultEphemeralMode
        self.saveConversationSummaries = saveConversationSummaries
        self.dismissKeyboardOnSend = dismissKeyboardOnSend
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.allowFinancialDataAccess = try container.decodeIfPresent(Bool.self, forKey: .allowFinancialDataAccess) ?? true
        self.allowDraftPreparation = try container.decodeIfPresent(Bool.self, forKey: .allowDraftPreparation) ?? true
        self.requireAppUnlockForAI = try container.decodeIfPresent(Bool.self, forKey: .requireAppUnlockForAI) ?? true
        self.excludeAIChatsFromCloudBackup = try container.decodeIfPresent(Bool.self, forKey: .excludeAIChatsFromCloudBackup) ?? true
        self.defaultEphemeralMode = try container.decodeIfPresent(Bool.self, forKey: .defaultEphemeralMode) ?? false
        self.saveConversationSummaries = try container.decodeIfPresent(Bool.self, forKey: .saveConversationSummaries) ?? true
        self.dismissKeyboardOnSend = try container.decodeIfPresent(Bool.self, forKey: .dismissKeyboardOnSend) ?? true
    }
}

nonisolated enum AIProgressStage: String, Sendable, Equatable {
    case idle
    case loadingModel
    case preparingContext
    case analyzing
    case runningTools
    case preparingChart
    case writingResponse
    case cancelled
    case failed

    var label: String {
        switch self {
        case .idle: return ""
        case .loadingModel: return "Loading offline model…"
        case .preparingContext: return "Preparing financial context…"
        case .analyzing: return "Understanding request…"
        case .runningTools: return "Querying PocketTrack ledger…"
        case .preparingChart: return "Building verified chart…"
        case .writingResponse: return "Writing response…"
        case .cancelled: return "Cancelled"
        case .failed: return "Generation failed"
        }
    }
}

nonisolated struct AIContextUsageSnapshot: Codable, Equatable, Sendable {
    let allocatedContextTokens: Int
    let currentPromptTokens: Int
    let reservedResponseTokens: Int
    let remainingContextTokens: Int
    let recentHistoryTokens: Int
    let retrievedMemoryTokens: Int
    let toolResultTokens: Int
    let estimatedCacheMB: Int
    let storedMessageCount: Int
    let modelTrainContextLimit: Int
    let compactionApplied: Bool
    let compactionExplanation: String?

    var utilizationFraction: Double {
        guard allocatedContextTokens > 0 else { return 0 }
        return min(1.0, Double(currentPromptTokens) / Double(allocatedContextTokens))
    }
}

// MARK: - Verified Structured Cards & Charts

nonisolated struct AIMetricItem: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let label: String
    let valueText: String
    let tone: Tone

    nonisolated enum Tone: String, Codable, Sendable {
        case neutral
        case positive
        case negative
        case warning
    }

    init(id: UUID = UUID(), label: String, valueText: String, tone: Tone = .neutral) {
        self.id = id
        self.label = label
        self.valueText = valueText
        self.tone = tone
    }
}

nonisolated struct AIFinancialSummaryCardData: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let sourceResultID: UUID
    let title: String
    let periodLabel: String
    let metrics: [AIMetricItem]
    let footnote: String?

    init(
        id: UUID = UUID(),
        sourceResultID: UUID,
        title: String,
        periodLabel: String,
        metrics: [AIMetricItem],
        footnote: String? = nil
    ) {
        self.id = id
        self.sourceResultID = sourceResultID
        self.title = title
        self.periodLabel = periodLabel
        self.metrics = metrics
        self.footnote = footnote
    }
}

nonisolated enum AIChartKind: String, Codable, CaseIterable, Sendable {
    case bar = "bar"
    case line = "line"
    case area = "area"
    case donut = "donut"
    case comparison = "comparison"
    case forecast = "forecast"
}

nonisolated struct AIChartPoint: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let label: String
    let series: String
    let value: Decimal
    let lowerBound: Decimal?
    let upperBound: Decimal?
    let sortIndex: Int
    let colorHex: String?
    let isProjected: Bool

    init(
        id: UUID = UUID(),
        label: String,
        series: String = "Amount",
        value: Decimal,
        lowerBound: Decimal? = nil,
        upperBound: Decimal? = nil,
        sortIndex: Int = 0,
        colorHex: String? = nil,
        isProjected: Bool = false
    ) {
        self.id = id
        self.label = label
        self.series = series
        self.value = value
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.sortIndex = sortIndex
        self.colorHex = colorHex
        self.isProjected = isProjected
    }

    var doubleValue: Double { NSDecimalNumber(decimal: value).doubleValue }
    var lowerDouble: Double? { lowerBound.map { NSDecimalNumber(decimal: $0).doubleValue } }
    var upperDouble: Double? { upperBound.map { NSDecimalNumber(decimal: $0).doubleValue } }
}

nonisolated enum AIDataClassification: String, Codable, Equatable, Sendable {
    case recordedActual = "recorded_actual"
    case projectedForecast = "projected_forecast"
    case scenarioPlan = "scenario_plan"

    var displayBadge: String {
        switch self {
        case .recordedActual: return "Recorded Actual"
        case .projectedForecast: return "Projected Forecast"
        case .scenarioPlan: return "Plan Scenario"
        }
    }
}

nonisolated struct AIChartSpec: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let sourceResultID: UUID
    let canonicalDatasetKey: String
    let dataClassification: AIDataClassification
    let title: String
    let subtitle: String
    let kind: AIChartKind
    let valueUnit: String
    let points: [AIChartPoint]
    let emptyReason: String?

    init(
        id: UUID = UUID(),
        sourceResultID: UUID,
        canonicalDatasetKey: String = "",
        dataClassification: AIDataClassification = .recordedActual,
        title: String,
        subtitle: String,
        kind: AIChartKind,
        valueUnit: String = "INR",
        points: [AIChartPoint],
        emptyReason: String? = nil
    ) {
        self.id = id
        self.sourceResultID = sourceResultID
        self.canonicalDatasetKey = canonicalDatasetKey.isEmpty ? sourceResultID.uuidString : canonicalDatasetKey
        self.dataClassification = dataClassification
        self.title = title
        self.subtitle = subtitle
        self.kind = kind
        self.valueUnit = valueUnit
        self.points = points
        self.emptyReason = emptyReason
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.sourceResultID = try container.decode(UUID.self, forKey: .sourceResultID)
        self.canonicalDatasetKey = try container.decodeIfPresent(String.self, forKey: .canonicalDatasetKey) ?? self.sourceResultID.uuidString
        self.title = try container.decode(String.self, forKey: .title)
        self.subtitle = try container.decode(String.self, forKey: .subtitle)
        self.kind = try container.decode(AIChartKind.self, forKey: .kind)
        self.valueUnit = try container.decodeIfPresent(String.self, forKey: .valueUnit) ?? "INR"
        self.points = try container.decode([AIChartPoint].self, forKey: .points)
        self.emptyReason = try container.decodeIfPresent(String.self, forKey: .emptyReason)
        if let decodedClass = try container.decodeIfPresent(AIDataClassification.self, forKey: .dataClassification) {
            self.dataClassification = decodedClass
        } else {
            self.dataClassification = self.kind == .forecast ? .projectedForecast : .recordedActual
        }
    }
}

nonisolated struct AITransactionListCardData: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let periodLabel: String
    let financialScope: String
    let totalMatchingCount: Int
    let totalExpensesFormatted: String
    let totalIncomeFormatted: String
    let items: [AITransactionSnippet]

    init(
        id: UUID = UUID(),
        periodLabel: String,
        financialScope: String = "personal_cashflow",
        totalMatchingCount: Int,
        totalExpensesFormatted: String,
        totalIncomeFormatted: String,
        items: [AITransactionSnippet]
    ) {
        self.id = id
        self.periodLabel = periodLabel
        self.financialScope = financialScope
        self.totalMatchingCount = totalMatchingCount
        self.totalExpensesFormatted = totalExpensesFormatted
        self.totalIncomeFormatted = totalIncomeFormatted
        self.items = items
    }
}

nonisolated struct AIInferencePass: Codable, Equatable, Sendable {
    let purpose: String
    let durationMs: Int
    let promptTokens: Int
}

nonisolated enum AIFailureClassification: String, Codable, Equatable, Sendable, CaseIterable {
    case intentResolutionFailure = "intent_resolution_failure"
    case invalidToolSelection = "invalid_tool_selection"
    case invalidToolArguments = "invalid_tool_arguments"
    case missingFinancialEvidence = "missing_financial_evidence"
    case emptyModelGeneration = "empty_model_generation"
    case malformedStructuredOutput = "malformed_structured_output"
    case contextExhaustion = "context_exhaustion"
    case generationCancellation = "generation_cancellation"
    case nativeDecodingFailure = "native_decoding_failure"
    case financialValidationRejection = "financial_validation_rejection"
    case conversationLifecycleConflict = "conversation_lifecycle_conflict"
    case thermalOrMemoryProtection = "thermal_or_memory_protection"

    var displayTitle: String {
        switch self {
        case .intentResolutionFailure: return "Intent resolution failure"
        case .invalidToolSelection: return "Invalid tool selection"
        case .invalidToolArguments: return "Invalid tool arguments"
        case .missingFinancialEvidence: return "Missing financial evidence"
        case .emptyModelGeneration: return "Empty model generation"
        case .malformedStructuredOutput: return "Malformed structured output"
        case .contextExhaustion: return "Context capacity exhaustion"
        case .generationCancellation: return "Generation cancellation"
        case .nativeDecodingFailure: return "Native decoding failure"
        case .financialValidationRejection: return "Financial validation rejection"
        case .conversationLifecycleConflict: return "Conversation lifecycle conflict"
        case .thermalOrMemoryProtection: return "Thermal or memory protection"
        }
    }

    func recoveryMessage(promptTokens: Int? = nil, contextCapacity: Int32? = nil) -> String {
        let nearOrOverContext: Bool = {
            guard let promptTokens, let contextCapacity, contextCapacity > 0 else { return false }
            return promptTokens >= Int(Double(contextCapacity) * 0.85)
        }()

        switch self {
        case .intentResolutionFailure:
            return "Could not match that request clearly. Your records were not changed. Try stating the metric and period, or start a new topic."
        case .invalidToolSelection:
            return "The local model picked an incompatible lookup for that question. Your records were not changed. Rephrase directly (for example, 'Total food spending this month') and retry."
        case .invalidToolArguments:
            return "The local model generated invalid query filters. Your records were not changed. Rephrase the date or category simply and retry."
        case .missingFinancialEvidence:
            return "No matching verified financial evidence was retrieved for that request. Your records were not changed. Check AI Financial Data Access or retry with a specific period."
        case .emptyModelGeneration:
            return "The local model returned an empty response. Your records were not changed. Tap Retry to run again."
        case .malformedStructuredOutput:
            return "The local model produced incomplete tool formatting. Your records were not changed. Tap Retry or rephrase in plain language."
        case .contextExhaustion:
            if let promptTokens, let contextCapacity, contextCapacity > 0 {
                return "This thread reached the active context limit (\(promptTokens)/\(contextCapacity) tokens). Start a new chat or shorten the request."
            }
            return "Active model context capacity was exceeded. Start a new chat or retry a more focused question."
        case .generationCancellation:
            return "Generation stopped before completion. Your records were not changed."
        case .nativeDecodingFailure:
            return "Local runtime decoding stopped unexpectedly. Your records were not changed. Tap Retry or reload the model in Model Setup."
        case .financialValidationRejection:
            if nearOrOverContext {
                return "Blocked an unverified figure from the model near the context limit. Start a new chat or retry."
            }
            return "Blocked an unverified financial figure from the model. Showing verified PocketTrack figures only, or tap Retry."
        case .conversationLifecycleConflict:
            return "This conversation changed before the response finished. Your financial records are safe."
        case .thermalOrMemoryProtection:
            return "Generation paused cleanly to protect device temperature or memory. Your conversation is saved."
        }
    }
}

nonisolated struct AITurnDiagnosticsTelemetry: Codable, Equatable, Sendable {
    let modelID: String
    let requestedBackend: String
    let actualBackend: String
    let requestedContextTokens: Int32
    let actualContextTokens: Int32
    let requestedProfile: String
    let effectiveProfile: String
    let cachePrecision: String
    let fallbackReason: String
    let downgradeReason: String
    let promptTokensUsed: Int
    let generatedTokens: Int
    let decodeTokensPerSecond: Double
    let prefillDurationMs: Int
    let timeToFirstTokenMs: Int
    let synthesisDurationMs: Int
    let totalDurationMs: Int
    var passes: [AIInferencePass]?
    let llmPassCount: Int
    let executedToolCount: Int
    let reusedToolCount: Int
    let modelReloadCount: Int
    let contextRebuildCount: Int
    let reusedPrefixTokens: Int
    let sampledPeakFootprintMB: Int
    let minAvailableMemoryMB: Int
    let thermalStateLabel: String
    let isLowPowerMode: Bool
    let finishReasonDisplay: String
    var failureClassification: AIFailureClassification? = nil
}

nonisolated enum AIDiagnosticEventKind: String, Codable, Equatable, Sendable {
    case backendChanged
    case contextResized
    case memoryPressure
    case thermalPolicy
    case modelUnloaded
    case generationCancelled
    case contextOverflowRecovered
    case repeatedToolSuppressed
    case financialValidationFailed
    case chartReused

    var displayTitle: String {
        switch self {
        case .backendChanged: return "Backend Changed"
        case .contextResized: return "Context Adjusted"
        case .memoryPressure: return "Memory Pressure"
        case .thermalPolicy: return "Thermal Policy"
        case .modelUnloaded: return "Model Unloaded"
        case .generationCancelled: return "Cancelled"
        case .contextOverflowRecovered: return "Overflow Recovered"
        case .repeatedToolSuppressed: return "Duplicate Suppressed"
        case .financialValidationFailed: return "Grounding Check"
        case .chartReused: return "Chart Reused"
        }
    }
}

nonisolated struct AIDiagnosticEvent: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let timestamp: Date
    let kind: AIDiagnosticEventKind
    let summary: String
    let failureClassification: AIFailureClassification?

    init(
        id: UUID = UUID(),
        timestamp: Date = .now,
        kind: AIDiagnosticEventKind,
        summary: String,
        failureClassification: AIFailureClassification? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.summary = summary
        self.failureClassification = failureClassification
    }
}

// MARK: - Planning & Assumptions

nonisolated enum AIPlanGoalKind: String, Codable, CaseIterable, Sendable {
    case savingsGoal = "savings_goal"
    case budgetReduction = "budget_reduction"
    case purchaseAffordability = "purchase_affordability"
    case emergencyFund = "emergency_fund"
    case friendDebtRepayment = "friend_debt_repayment"
    case categoryRebalancing = "category_rebalancing"
}

nonisolated struct AIPlanningAssumptions: Codable, Equatable, Sendable {
    var originalAssumedMonthlyIncome: Decimal? = nil
    var assumedMonthlyIncome: Decimal? = nil
    var originalExpectedMonthlyExpenses: Decimal? = nil
    var expectedMonthlyExpenses: Decimal? = nil
    var essentialMonthlyExpense: Decimal? = nil
    var discretionaryMonthlyExpense: Decimal? = nil
    var additionalMonthlyExpense: Decimal? = nil
    var oneTimePlannedExpense: Decimal? = nil
    var currentSavingsAvailable: Decimal? = nil
    var savingsGoalAmount: Decimal? = nil
    var savingsGoalDescription: String? = nil
    var savingsGoalTargetDateISO: String? = nil
    var essentialCategoryOverrides: [String] = []
    var discretionaryCategoryOverrides: [String] = []
    var friendRepaymentNote: String? = nil

    static let none = AIPlanningAssumptions()

    init(
        originalAssumedMonthlyIncome: Decimal? = nil,
        assumedMonthlyIncome: Decimal? = nil,
        originalExpectedMonthlyExpenses: Decimal? = nil,
        expectedMonthlyExpenses: Decimal? = nil,
        essentialMonthlyExpense: Decimal? = nil,
        discretionaryMonthlyExpense: Decimal? = nil,
        additionalMonthlyExpense: Decimal? = nil,
        oneTimePlannedExpense: Decimal? = nil,
        currentSavingsAvailable: Decimal? = nil,
        savingsGoalAmount: Decimal? = nil,
        savingsGoalDescription: String? = nil,
        savingsGoalTargetDateISO: String? = nil,
        essentialCategoryOverrides: [String] = [],
        discretionaryCategoryOverrides: [String] = [],
        friendRepaymentNote: String? = nil
    ) {
        self.originalAssumedMonthlyIncome = originalAssumedMonthlyIncome
        self.assumedMonthlyIncome = assumedMonthlyIncome
        self.originalExpectedMonthlyExpenses = originalExpectedMonthlyExpenses
        self.expectedMonthlyExpenses = expectedMonthlyExpenses
        self.essentialMonthlyExpense = essentialMonthlyExpense
        self.discretionaryMonthlyExpense = discretionaryMonthlyExpense
        self.additionalMonthlyExpense = additionalMonthlyExpense
        self.oneTimePlannedExpense = oneTimePlannedExpense
        self.currentSavingsAvailable = currentSavingsAvailable
        self.savingsGoalAmount = savingsGoalAmount
        self.savingsGoalDescription = savingsGoalDescription
        self.savingsGoalTargetDateISO = savingsGoalTargetDateISO
        self.essentialCategoryOverrides = essentialCategoryOverrides
        self.discretionaryCategoryOverrides = discretionaryCategoryOverrides
        self.friendRepaymentNote = friendRepaymentNote
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.originalAssumedMonthlyIncome = try c.decodeIfPresent(Decimal.self, forKey: .originalAssumedMonthlyIncome)
        self.assumedMonthlyIncome = try c.decodeIfPresent(Decimal.self, forKey: .assumedMonthlyIncome)
        self.originalExpectedMonthlyExpenses = try c.decodeIfPresent(Decimal.self, forKey: .originalExpectedMonthlyExpenses)
        self.expectedMonthlyExpenses = try c.decodeIfPresent(Decimal.self, forKey: .expectedMonthlyExpenses)
        self.essentialMonthlyExpense = try c.decodeIfPresent(Decimal.self, forKey: .essentialMonthlyExpense)
        self.discretionaryMonthlyExpense = try c.decodeIfPresent(Decimal.self, forKey: .discretionaryMonthlyExpense)
        self.additionalMonthlyExpense = try c.decodeIfPresent(Decimal.self, forKey: .additionalMonthlyExpense)
        self.oneTimePlannedExpense = try c.decodeIfPresent(Decimal.self, forKey: .oneTimePlannedExpense)
        self.currentSavingsAvailable = try c.decodeIfPresent(Decimal.self, forKey: .currentSavingsAvailable)
        self.savingsGoalAmount = try c.decodeIfPresent(Decimal.self, forKey: .savingsGoalAmount)
        self.savingsGoalDescription = try c.decodeIfPresent(String.self, forKey: .savingsGoalDescription)
        self.savingsGoalTargetDateISO = try c.decodeIfPresent(String.self, forKey: .savingsGoalTargetDateISO)
        self.essentialCategoryOverrides = try c.decodeIfPresent([String].self, forKey: .essentialCategoryOverrides) ?? []
        self.discretionaryCategoryOverrides = try c.decodeIfPresent([String].self, forKey: .discretionaryCategoryOverrides) ?? []
        self.friendRepaymentNote = try c.decodeIfPresent(String.self, forKey: .friendRepaymentNote)
    }

    var isEmpty: Bool {
        originalAssumedMonthlyIncome == nil
            && assumedMonthlyIncome == nil
            && originalExpectedMonthlyExpenses == nil
            && expectedMonthlyExpenses == nil
            && essentialMonthlyExpense == nil
            && discretionaryMonthlyExpense == nil
            && additionalMonthlyExpense == nil
            && oneTimePlannedExpense == nil
            && currentSavingsAvailable == nil
            && savingsGoalAmount == nil
            && (savingsGoalDescription?.isEmpty ?? true)
            && (savingsGoalTargetDateISO?.isEmpty ?? true)
            && essentialCategoryOverrides.isEmpty
            && discretionaryCategoryOverrides.isEmpty
            && (friendRepaymentNote?.isEmpty ?? true)
    }

    /// True when both hypothetical monthly income and total expected expenses are known.
    var hasCompleteHypotheticalMonthlyBudget: Bool {
        assumedMonthlyIncome != nil && effectiveExpectedMonthlyExpenses != nil
    }

    /// Total hypothetical monthly expenses including optional additional obligations.
    var effectiveExpectedMonthlyExpenses: Decimal? {
        if let total = expectedMonthlyExpenses {
            return total + max(.zero, additionalMonthlyExpense ?? .zero)
        }
        if let essential = essentialMonthlyExpense, let discretionary = discretionaryMonthlyExpense {
            return essential + discretionary + max(.zero, additionalMonthlyExpense ?? .zero)
        }
        return nil
    }

    var hypotheticalNetCashflow: Decimal? {
        guard let inc = assumedMonthlyIncome, let exp = effectiveExpectedMonthlyExpenses else { return nil }
        return inc - exp
    }

    var hypotheticalSavingsSurplus: Decimal? {
        hypotheticalNetCashflow.map { max(.zero, $0) }
    }

    var hypotheticalMonthlyShortfall: Decimal? {
        hypotheticalNetCashflow.map { max(.zero, -$0) }
    }

    /// Applies a typed partial update while preserving unchanged fields and original baseline values.
    func applyingPatch(_ override: AIPlanningAssumptions) -> AIPlanningAssumptions {
        var result = self
        if let v = override.assumedMonthlyIncome {
            if result.originalAssumedMonthlyIncome == nil {
                result.originalAssumedMonthlyIncome = result.assumedMonthlyIncome ?? v
            }
            result.assumedMonthlyIncome = v
        }
        if let orig = override.originalAssumedMonthlyIncome, result.originalAssumedMonthlyIncome == nil {
            result.originalAssumedMonthlyIncome = orig
        }
        if let v = override.expectedMonthlyExpenses {
            if result.originalExpectedMonthlyExpenses == nil {
                result.originalExpectedMonthlyExpenses = result.expectedMonthlyExpenses ?? v
            }
            result.expectedMonthlyExpenses = v
        }
        if let orig = override.originalExpectedMonthlyExpenses, result.originalExpectedMonthlyExpenses == nil {
            result.originalExpectedMonthlyExpenses = orig
        }
        if let v = override.essentialMonthlyExpense { result.essentialMonthlyExpense = v }
        if let v = override.discretionaryMonthlyExpense { result.discretionaryMonthlyExpense = v }
        if let v = override.additionalMonthlyExpense { result.additionalMonthlyExpense = v }
        if let v = override.oneTimePlannedExpense { result.oneTimePlannedExpense = v }
        if let v = override.currentSavingsAvailable { result.currentSavingsAvailable = v }
        if let v = override.savingsGoalAmount { result.savingsGoalAmount = v }
        if let d = override.savingsGoalDescription, !d.isEmpty { result.savingsGoalDescription = d }
        if let t = override.savingsGoalTargetDateISO, !t.isEmpty { result.savingsGoalTargetDateISO = t }
        if !override.essentialCategoryOverrides.isEmpty {
            let combined = Set(result.essentialCategoryOverrides.map { $0.lowercased() })
            var updated = result.essentialCategoryOverrides
            for item in override.essentialCategoryOverrides where !combined.contains(item.lowercased()) {
                updated.append(item)
            }
            result.essentialCategoryOverrides = updated
            result.discretionaryCategoryOverrides.removeAll { d in
                override.essentialCategoryOverrides.contains { $0.caseInsensitiveCompare(d) == .orderedSame }
            }
        }
        if !override.discretionaryCategoryOverrides.isEmpty {
            let combined = Set(result.discretionaryCategoryOverrides.map { $0.lowercased() })
            var updated = result.discretionaryCategoryOverrides
            for item in override.discretionaryCategoryOverrides where !combined.contains(item.lowercased()) {
                updated.append(item)
            }
            result.discretionaryCategoryOverrides = updated
            result.essentialCategoryOverrides.removeAll { e in
                override.discretionaryCategoryOverrides.contains { $0.caseInsensitiveCompare(e) == .orderedSame }
            }
        }
        if let note = override.friendRepaymentNote, !note.isEmpty {
            result.friendRepaymentNote = note
        }
        return result
    }

    func merged(with override: AIPlanningAssumptions) -> AIPlanningAssumptions {
        applyingPatch(override)
    }

    var promptSummaryLines: [String] {
        var lines: [String] = []
        if let origInc = originalAssumedMonthlyIncome, let curInc = assumedMonthlyIncome, origInc != curInc {
            lines.append("original_hypothetical_monthly_income=\(INRFormatter.string(from: origInc))")
        }
        if let inc = assumedMonthlyIncome {
            lines.append("current_hypothetical_monthly_income=\(INRFormatter.string(from: inc))")
        }
        if let origExp = originalExpectedMonthlyExpenses, let curExp = expectedMonthlyExpenses, origExp != curExp {
            lines.append("original_hypothetical_monthly_expenses=\(INRFormatter.string(from: origExp))")
        }
        if let exp = expectedMonthlyExpenses {
            lines.append("current_hypothetical_monthly_expenses=\(INRFormatter.string(from: exp))")
        }
        if let essential = essentialMonthlyExpense {
            lines.append("essential_monthly_expense=\(INRFormatter.string(from: essential))")
        }
        if let discretionary = discretionaryMonthlyExpense {
            lines.append("discretionary_monthly_expense=\(INRFormatter.string(from: discretionary))")
        }
        if let addExp = additionalMonthlyExpense {
            lines.append("additional_monthly_expense=\(INRFormatter.string(from: addExp))")
        }
        if let oneTime = oneTimePlannedExpense {
            lines.append("one_time_planned_expense=\(INRFormatter.string(from: oneTime))")
        }
        if let net = hypotheticalNetCashflow,
           let surplus = hypotheticalSavingsSurplus,
           let shortfall = hypotheticalMonthlyShortfall {
            lines.append("hypothetical_monthly_net_cashflow=\(INRFormatter.string(from: net))")
            lines.append("hypothetical_monthly_savings_surplus=\(INRFormatter.string(from: surplus))")
            lines.append("hypothetical_monthly_shortfall=\(INRFormatter.string(from: shortfall))")
        }
        if let sav = currentSavingsAvailable {
            lines.append("explicit_existing_savings=\(INRFormatter.string(from: sav))")
        }
        if let goalAmt = savingsGoalAmount {
            lines.append("savings_goal_amount=\(INRFormatter.string(from: goalAmt))")
        }
        if let goalDesc = savingsGoalDescription, !goalDesc.isEmpty {
            lines.append("savings_goal_description=\(goalDesc)")
        }
        if let goalDate = savingsGoalTargetDateISO, !goalDate.isEmpty {
            lines.append("savings_goal_target_date=\(goalDate)")
        }
        if !essentialCategoryOverrides.isEmpty {
            lines.append("essential_categories=\(essentialCategoryOverrides.joined(separator: ","))")
        }
        if !discretionaryCategoryOverrides.isEmpty {
            lines.append("discretionary_categories=\(discretionaryCategoryOverrides.joined(separator: ","))")
        }
        if let note = friendRepaymentNote, !note.isEmpty {
            lines.append("friend_repayment_note=\(note)")
        }
        return lines
    }
}

nonisolated struct AIPlanScenario: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let summary: String
    let monthlyRequiredSaving: Decimal
    let estimatedMonthsToTarget: Int?
    let monthlySurplusAfterGoal: Decimal
    let feasibilityLabel: String
    let tradeOffs: [String]
}

nonisolated struct AIPlanStep: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let detail: String
    let targetMonthlyDelta: Decimal?
    let categoryName: String?
    var isCompleted: Bool

    init(
        id: UUID = UUID(),
        title: String,
        detail: String,
        targetMonthlyDelta: Decimal? = nil,
        categoryName: String? = nil,
        isCompleted: Bool = false
    ) {
        self.id = id
        self.title = title
        self.detail = detail
        self.targetMonthlyDelta = targetMonthlyDelta
        self.categoryName = categoryName
        self.isCompleted = isCompleted
    }
}

nonisolated struct AIPlanGoal: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let sourceResultID: UUID
    let title: String
    let kind: AIPlanGoalKind
    let targetAmount: Decimal
    let horizonMonths: Int
    let baselineMonthlyIncome: Decimal
    let baselineMonthlyExpense: Decimal
    let essentialMonthlyEstimate: Decimal
    let discretionaryMonthlyEstimate: Decimal
    let unclassifiedMonthlyEstimate: Decimal
    let assumptions: [String]
    let risks: [String]
    var steps: [AIPlanStep]
    let scenarios: [AIPlanScenario]
    var monthlyRequest: AIMonthlyBudgetIntent?
    var monthlyAllocations: [AIMonthlyAllocation]?
    var savingsBasis: AISavingsBasis?
    let createdAt: Date
    var updatedAt: Date
}

// MARK: - Action & Confirmation Drafts

nonisolated enum AIPendingActionStatus: String, Codable, Sendable {
    case awaitingConfirmation
    case confirmed
    case dismissed
    case staleConflict
}

nonisolated struct AIEditTargetSnapshot: Codable, Equatable, Sendable {
    let transactionID: UUID
    let originalAmount: Decimal
    let originalTypeRaw: String
    let originalPaymentMethodRaw: String
    let originalCategoryID: UUID?
    let originalDate: Date
    let originalNote: String
}

nonisolated enum AIPendingActionPayload: Codable, Equatable, Sendable {
    case createPersonalTransaction(
        amount: Decimal,
        typeRaw: String,
        paymentMethodRaw: String,
        categoryID: UUID?,
        categoryName: String?,
        note: String,
        date: Date
    )
    case editTransaction(
        snapshot: AIEditTargetSnapshot,
        newAmount: Decimal,
        newPaymentMethodRaw: String,
        newCategoryID: UUID?,
        newCategoryName: String?,
        newNote: String,
        newDate: Date
    )
    case deleteTransaction(
        snapshot: AIEditTargetSnapshot,
        categoryName: String?
    )
    case createFriendLedger(
        friendID: UUID,
        friendName: String,
        amount: Decimal,
        ledgerKindRaw: String,
        paymentMethodRaw: String,
        note: String,
        date: Date
    )
    case upsertBudget(
        existingBudgetID: UUID?,
        existingBudgetAmount: Decimal? = nil,
        amount: Decimal,
        kindRaw: String,
        categoryID: UUID?,
        categoryName: String?,
        monthAnchorDate: Date
    )
}

nonisolated struct AIPendingActionDraft: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let title: String
    let subtitle: String
    let warningMessage: String?
    let payload: AIPendingActionPayload
    var status: AIPendingActionStatus

    init(
        id: UUID = UUID(),
        title: String,
        subtitle: String,
        warningMessage: String? = nil,
        payload: AIPendingActionPayload,
        status: AIPendingActionStatus = .awaitingConfirmation
    ) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.warningMessage = warningMessage
        self.payload = payload
        self.status = status
    }
}

// MARK: - Tool Calling & Conversation Models

nonisolated struct AIToolCallRecord: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    let toolName: String
    let argumentsJSON: String
    let succeeded: Bool
    let summaryText: String
    let durationMs: Int
    // Kept within this conversation only. Never sent to runtime diagnostics.
    var correctedFrom: AIToolCallPayload?
    var cacheHit: Bool?
}

nonisolated enum AITurnStatus: String, Codable, Sendable {
    case inProgress, completed, awaitingInput, cancelled, failed, unknown
}

nonisolated struct AIChatMessage: Identifiable, Codable, Equatable, Sendable {
    nonisolated enum Role: String, Codable, Sendable {
        case user
        case assistant
        case systemNotice
    }

    let id: UUID
    let role: Role
    var content: String
    let createdAt: Date
    var monthlyRequest: AIMonthlyBudgetIntent?
    var failedPasses: [AIInferencePass]?
    var turnStatus: AITurnStatus?
    var turnMode: AIExecutionMode?
    var turnTelemetry: AITurnDiagnosticsTelemetry?
    var verifiedScope: AIFinancialQueryScope?
    var toolCalls: [AIToolCallRecord]
    var summaryCards: [AIFinancialSummaryCardData]
    var charts: [AIChartSpec]
    var transactionLists: [AITransactionListCardData]
    var plans: [AIPlanGoal]
    var actionDrafts: [AIPendingActionDraft]
    var validationWarnings: [String]
    var diagnosticsSummary: String?
    var failureClassification: AIFailureClassification?
    var usedFinancialData: Bool

    init(
        id: UUID = UUID(),
        role: Role,
        content: String,
        createdAt: Date = .now,
        toolCalls: [AIToolCallRecord] = [],
        summaryCards: [AIFinancialSummaryCardData] = [],
        charts: [AIChartSpec] = [],
        transactionLists: [AITransactionListCardData] = [],
        plans: [AIPlanGoal] = [],
        actionDrafts: [AIPendingActionDraft] = [],
        validationWarnings: [String] = [],
        diagnosticsSummary: String? = nil,
        failureClassification: AIFailureClassification? = nil,
        usedFinancialData: Bool = false
    ) {
        self.id = id
        self.role = role
        self.content = content
        self.createdAt = createdAt
        self.toolCalls = toolCalls
        self.summaryCards = summaryCards
        self.charts = charts
        self.transactionLists = transactionLists
        self.plans = plans
        self.actionDrafts = actionDrafts
        self.validationWarnings = validationWarnings
        self.diagnosticsSummary = diagnosticsSummary
        self.failureClassification = failureClassification
        self.usedFinancialData = usedFinancialData
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.role = try container.decode(Role.self, forKey: .role)
        self.content = try container.decode(String.self, forKey: .content)
        self.createdAt = try container.decodeIfPresent(Date.self, forKey: .createdAt) ?? .now
        self.monthlyRequest = try container.decodeIfPresent(AIMonthlyBudgetIntent.self, forKey: .monthlyRequest)
        self.failedPasses = try container.decodeIfPresent([AIInferencePass].self, forKey: .failedPasses)
        self.turnStatus = try container.decodeIfPresent(AITurnStatus.self, forKey: .turnStatus)
        self.turnMode = try container.decodeIfPresent(AIExecutionMode.self, forKey: .turnMode)
        self.turnTelemetry = try container.decodeIfPresent(AITurnDiagnosticsTelemetry.self, forKey: .turnTelemetry)
        self.verifiedScope = try container.decodeIfPresent(AIFinancialQueryScope.self, forKey: .verifiedScope)
        self.toolCalls = try container.decodeIfPresent([AIToolCallRecord].self, forKey: .toolCalls) ?? []
        self.summaryCards = try container.decodeIfPresent([AIFinancialSummaryCardData].self, forKey: .summaryCards) ?? []
        self.charts = try container.decodeIfPresent([AIChartSpec].self, forKey: .charts) ?? []
        self.transactionLists = try container.decodeIfPresent([AITransactionListCardData].self, forKey: .transactionLists) ?? []
        self.plans = try container.decodeIfPresent([AIPlanGoal].self, forKey: .plans) ?? []
        self.actionDrafts = try container.decodeIfPresent([AIPendingActionDraft].self, forKey: .actionDrafts) ?? []
        self.validationWarnings = try container.decodeIfPresent([String].self, forKey: .validationWarnings) ?? []
        self.diagnosticsSummary = try container.decodeIfPresent(String.self, forKey: .diagnosticsSummary)
        self.failureClassification = try container.decodeIfPresent(AIFailureClassification.self, forKey: .failureClassification)
        self.usedFinancialData = try container.decodeIfPresent(Bool.self, forKey: .usedFinancialData) ?? false
    }
}

nonisolated struct AIConversationMemorySummary: Codable, Equatable, Sendable {
    var conciseSummary: String = ""
    var activeMonthISO: String?
    var activeCategoryName: String?
    var activeFriendName: String?
    var activePeriodPresetRaw: String? = nil
    var activeStartISO: String? = nil
    var activeEndISO: String? = nil
    var activeTransactionTypeRaw: String? = nil
    var activePaymentMethodRaw: String? = nil
    var activeOperationRaw: String? = nil
    var previousMonthISO: String? = nil
    var previousPeriodPresetRaw: String? = nil
    var previousStartISO: String? = nil
    var previousEndISO: String? = nil
    var previousPeriodLabel: String? = nil
    var lastLargestExpenseNote: String? = nil
    var lastLargestExpenseAmount: Decimal? = nil
    var recentGoalTitles: [String] = []
    var planningAssumptions: AIPlanningAssumptions = .none
    var verifiedFactBullets: [String] = []
    var unresolvedQuestions: [String] = []
    var summarizedMessageIDs: [UUID] = []
    var lastSummarizedAt: Date? = nil
    var lastUpdatedAt: Date = .now

    init(
        conciseSummary: String = "",
        activeMonthISO: String? = nil,
        activeCategoryName: String? = nil,
        activeFriendName: String? = nil,
        activePeriodPresetRaw: String? = nil,
        activeStartISO: String? = nil,
        activeEndISO: String? = nil,
        activeTransactionTypeRaw: String? = nil,
        activePaymentMethodRaw: String? = nil,
        activeOperationRaw: String? = nil,
        previousMonthISO: String? = nil,
        previousPeriodPresetRaw: String? = nil,
        previousStartISO: String? = nil,
        previousEndISO: String? = nil,
        previousPeriodLabel: String? = nil,
        lastLargestExpenseNote: String? = nil,
        lastLargestExpenseAmount: Decimal? = nil,
        recentGoalTitles: [String] = [],
        planningAssumptions: AIPlanningAssumptions = .none,
        verifiedFactBullets: [String] = [],
        unresolvedQuestions: [String] = [],
        summarizedMessageIDs: [UUID] = [],
        lastSummarizedAt: Date? = nil,
        lastUpdatedAt: Date = .now
    ) {
        self.conciseSummary = conciseSummary
        self.activeMonthISO = activeMonthISO
        self.activeCategoryName = activeCategoryName
        self.activeFriendName = activeFriendName
        self.activePeriodPresetRaw = activePeriodPresetRaw
        self.activeStartISO = activeStartISO
        self.activeEndISO = activeEndISO
        self.activeTransactionTypeRaw = activeTransactionTypeRaw
        self.activePaymentMethodRaw = activePaymentMethodRaw
        self.activeOperationRaw = activeOperationRaw
        self.previousMonthISO = previousMonthISO
        self.previousPeriodPresetRaw = previousPeriodPresetRaw
        self.previousStartISO = previousStartISO
        self.previousEndISO = previousEndISO
        self.previousPeriodLabel = previousPeriodLabel
        self.lastLargestExpenseNote = lastLargestExpenseNote
        self.lastLargestExpenseAmount = lastLargestExpenseAmount
        self.recentGoalTitles = recentGoalTitles
        self.planningAssumptions = planningAssumptions
        self.verifiedFactBullets = verifiedFactBullets
        self.unresolvedQuestions = unresolvedQuestions
        self.summarizedMessageIDs = summarizedMessageIDs
        self.lastSummarizedAt = lastSummarizedAt
        self.lastUpdatedAt = lastUpdatedAt
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.conciseSummary = try container.decodeIfPresent(String.self, forKey: .conciseSummary) ?? ""
        self.activeMonthISO = try container.decodeIfPresent(String.self, forKey: .activeMonthISO)
        self.activeCategoryName = try container.decodeIfPresent(String.self, forKey: .activeCategoryName)
        self.activeFriendName = try container.decodeIfPresent(String.self, forKey: .activeFriendName)
        self.activePeriodPresetRaw = try container.decodeIfPresent(String.self, forKey: .activePeriodPresetRaw)
        self.activeStartISO = try container.decodeIfPresent(String.self, forKey: .activeStartISO)
        self.activeEndISO = try container.decodeIfPresent(String.self, forKey: .activeEndISO)
        self.activeTransactionTypeRaw = try container.decodeIfPresent(String.self, forKey: .activeTransactionTypeRaw)
        self.activePaymentMethodRaw = try container.decodeIfPresent(String.self, forKey: .activePaymentMethodRaw)
        self.activeOperationRaw = try container.decodeIfPresent(String.self, forKey: .activeOperationRaw)
        self.previousMonthISO = try container.decodeIfPresent(String.self, forKey: .previousMonthISO)
        self.previousPeriodPresetRaw = try container.decodeIfPresent(String.self, forKey: .previousPeriodPresetRaw)
        self.previousStartISO = try container.decodeIfPresent(String.self, forKey: .previousStartISO)
        self.previousEndISO = try container.decodeIfPresent(String.self, forKey: .previousEndISO)
        self.previousPeriodLabel = try container.decodeIfPresent(String.self, forKey: .previousPeriodLabel)
        self.lastLargestExpenseNote = try container.decodeIfPresent(String.self, forKey: .lastLargestExpenseNote)
        self.lastLargestExpenseAmount = try container.decodeIfPresent(Decimal.self, forKey: .lastLargestExpenseAmount)
        self.recentGoalTitles = try container.decodeIfPresent([String].self, forKey: .recentGoalTitles) ?? []
        self.planningAssumptions = try container.decodeIfPresent(AIPlanningAssumptions.self, forKey: .planningAssumptions) ?? .none
        self.verifiedFactBullets = try container.decodeIfPresent([String].self, forKey: .verifiedFactBullets) ?? []
        self.unresolvedQuestions = try container.decodeIfPresent([String].self, forKey: .unresolvedQuestions) ?? []
        self.summarizedMessageIDs = try container.decodeIfPresent([UUID].self, forKey: .summarizedMessageIDs) ?? []
        self.lastSummarizedAt = try container.decodeIfPresent(Date.self, forKey: .lastSummarizedAt)
        self.lastUpdatedAt = try container.decodeIfPresent(Date.self, forKey: .lastUpdatedAt) ?? .now
    }
}

nonisolated struct AIConversation: Identifiable, Codable, Equatable, Sendable {
    let id: UUID
    var title: String
    var mode: AIExecutionMode
    var isEphemeral: Bool
    var messages: [AIChatMessage]
    var memory: AIConversationMemorySummary
    let createdAt: Date
    var updatedAt: Date

    init(
        id: UUID = UUID(),
        title: String = "New PocketTrack AI Chat",
        mode: AIExecutionMode = .auto,
        isEphemeral: Bool = false,
        messages: [AIChatMessage] = [],
        memory: AIConversationMemorySummary = AIConversationMemorySummary(),
        createdAt: Date = .now,
        updatedAt: Date = .now
    ) {
        self.id = id
        self.title = title
        self.mode = mode
        self.isEphemeral = isEphemeral
        self.messages = messages
        self.memory = memory
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}
