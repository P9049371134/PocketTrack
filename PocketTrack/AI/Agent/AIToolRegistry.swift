//
//  AIToolRegistry.swift
//  PocketTrack
//
//  Strict schema-validated local tool registry enforcing live privacy/App-Lock
//  boundaries (P6-03), finite range-checked integer/Decimal conversions (P6-05),
//  editable planning assumptions (P6-11), scenario charts, and verified outputs.
//

import Foundation
import SwiftData

nonisolated struct AIToolCallPayload: Codable, Equatable, Sendable {
    let name: String
    let arguments: [String: AnyCodableValue]
}

nonisolated enum AnyCodableValue: Codable, Equatable, Sendable {
    case string(String)
    case number(Double)
    case bool(Bool)
    case null

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let b = try? container.decode(Bool.self) {
            self = .bool(b)
        } else if let n = try? container.decode(Double.self) {
            self = .number(n)
        } else if let s = try? container.decode(String.self) {
            self = .string(s)
        } else {
            self = .null
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let s): try container.encode(s)
        case .number(let n): try container.encode(n)
        case .bool(let b): try container.encode(b)
        case .null: try container.encodeNil()
        }
    }

    var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number(let n):
            guard n.isFinite else { return nil }
            if floor(n) == n, n >= Double(Int64.min), n <= Double(Int64.max) {
                return String(Int64(n))
            }
            return String(n)
        case .bool(let b): return String(b)
        case .null: return nil
        }
    }

    /// Finite, overflow-safe integer extraction preventing Swift runtime traps on extreme JSON values (P6-05).
    var intValue: Int? {
        switch self {
        case .number(let n):
            guard n.isFinite, n >= Double(Int.min), n <= Double(Int.max) else { return nil }
            let truncated = n.rounded(.towardZero)
            guard truncated == n else { return nil }
            return Int(exactly: truncated)
        case .string(let s):
            return Int(s.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    func boundedIntValue(in range: ClosedRange<Int>) -> Int? {
        guard let exact = intValue else { return nil }
        return max(range.lowerBound, min(range.upperBound, exact))
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let b): return b
        case .string(let s):
            let l = s.lowercased()
            if l == "true" { return true }
            if l == "false" { return false }
            return nil
        default: return nil
        }
    }

    /// Strict monetary Decimal conversion without silent rounding/truncation (P6-05).
    var decimalValue: Decimal? {
        switch self {
        case .number(let n):
            guard n.isFinite, !n.isNaN else { return nil }
            let candidate = Decimal(n)
            let normalizedText = NSDecimalNumber(decimal: candidate).stringValue
            if case .success(let d) = DecimalAmountParser.parse(normalizedText) {
                return d
            }
            return nil
        case .string(let s):
            if case .success(let d) = DecimalAmountParser.parse(s) {
                return d
            }
            return nil
        default:
            return nil
        }
    }

    /// Zero is meaningful for forecasts and balances, never a transaction amount.
    var planningAmount: Decimal? {
        if case .number(let n) = self, n == 0 { return .zero }
        if case .string(let raw) = self,
           raw.trimmingCharacters(in: .whitespacesAndNewlines).range(of: #"^0+(?:\.0{1,2})?$"#, options: .regularExpression) != nil {
            return .zero
        }
        return decimalValue
    }

    var hasInvalidMonetaryInput: Bool {
        switch self {
        case .null: return false
        default: return decimalValue == nil
        }
    }
}

nonisolated struct AIToolExecutionOutput: Sendable {
    let toolRecord: AIToolCallRecord
    let responseJSONForLLM: String
    let summaryCard: AIFinancialSummaryCardData?
    let chartSpec: AIChartSpec?
    let transactionListCard: AITransactionListCardData?
    let planGoal: AIPlanGoal?
    let actionDraft: AIPendingActionDraft?
    let snapshotResult: AIFinancialSnapshotQueryResult?
    let verifiedNumericValues: [Decimal]
    let groundingFacts: AISemanticGroundingFacts
    let usedFinancialData: Bool
    let isReadOnlyCacheable: Bool

    init(
        toolRecord: AIToolCallRecord,
        responseJSONForLLM: String,
        summaryCard: AIFinancialSummaryCardData? = nil,
        chartSpec: AIChartSpec? = nil,
        transactionListCard: AITransactionListCardData? = nil,
        planGoal: AIPlanGoal? = nil,
        actionDraft: AIPendingActionDraft? = nil,
        snapshotResult: AIFinancialSnapshotQueryResult? = nil,
        verifiedNumericValues: [Decimal],
        groundingFacts: AISemanticGroundingFacts = .empty,
        usedFinancialData: Bool,
        isReadOnlyCacheable: Bool = true
    ) {
        self.toolRecord = toolRecord
        self.responseJSONForLLM = responseJSONForLLM
        self.summaryCard = summaryCard
        self.chartSpec = chartSpec
        self.transactionListCard = transactionListCard
        self.planGoal = planGoal
        self.actionDraft = actionDraft
        self.snapshotResult = snapshotResult
        self.verifiedNumericValues = verifiedNumericValues
        self.groundingFacts = groundingFacts
        self.usedFinancialData = usedFinancialData
        self.isReadOnlyCacheable = isReadOnlyCacheable
    }
}

@MainActor
enum AIToolRegistry {
    nonisolated static let allToolNames: [String] = [
        "get_financial_overview",
        "query_category_inventory",
        "query_financial_summary",
        "compare_periods",
        "analyze_spending_history",
        "forecast_spending",
        "build_financial_plan",
        "query_friends",
        "generate_chart",
        "prepare_transaction_draft",
        "prepare_edit_transaction_draft",
        "prepare_delete_transaction_draft",
        "prepare_friend_ledger_draft",
        "prepare_budget_draft"
    ]

    nonisolated static let readOnlyTools: Set<String> = [
        "get_financial_overview",
        "query_category_inventory",
        "query_financial_summary",
        "compare_periods",
        "analyze_spending_history",
        "forecast_spending",
        "query_friends",
        "generate_chart",
        "build_financial_plan"
    ]

    /// Semantic canonical signature resolving omitted defaults, date aliases, category aliases,
    /// chart format aliases ("pie"/"circular" -> "donut"), currency, and financial data revision (P7.1-07).
    static func validPeriod(_ call: AIToolCallPayload) -> Bool {
        guard ["query_financial_summary", "generate_chart", "compare_periods"].contains(call.name) else { return true }
        let args = call.arguments
        for key in ["period", "primary_period", "comparison_period"] {
            guard let arg = args[key], arg != .null else { continue }
            guard let preset = AIQueryPeriodPreset(rawValue: arg.stringValue ?? "") else { return false }
            if preset == .custom && (key != "period" || call.name == "compare_periods" ||
                args["chart_kind"]?.stringValue == "period_comparison") { return false }
        }
        for key in ["primary_month_yyyy_mm", "comparison_month_yyyy_mm"] {
            if let value = args[key], value != .null,
               value.stringValue?.range(of: #"^20\d\d-(?:0[1-9]|1[0-2])$"#, options: .regularExpression) == nil { return false }
        }
        let start = args["start_iso"]?.stringValue
        let end = args["end_iso"]?.stringValue
        let month = args["month_yyyy_mm"]?.stringValue
        let period = args["period"]?.stringValue
        if start != nil || end != nil || month != nil {
            guard period == nil || period == "custom" else { return false }
            if let month {
                return start == nil && end == nil && month.range(of: #"^20\d{2}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil
            }
            guard let start, let end, start <= end else { return false }
            return [start, end].allSatisfy { day in
                guard let parsed = FinancialQueryService.parseISODate(day) else { return false }
                return FinancialQueryService.isoDayString(parsed) == day
            }
        }
        return period != "custom"
    }

    static func canonicalSignature(
        for call: AIToolCallPayload,
        referenceDate: Date = .now,
        financialDataRevision: String = "",
        calendar: Calendar = .current
    ) -> String {
        let ignoredGenericCat: Set<String> = ["all", "expense", "expenses", "spending", "income", "transaction", "transactions"]
        let revTag = financialDataRevision.isEmpty ? "" : "|rev:\(financialDataRevision)"

        switch call.name {
        case "get_financial_overview":
            return "get_financial_overview|personal+categories+budgets+friends\(revTag)"

        case "query_category_inventory":
            let incArchived = call.arguments["include_archived"]?.boolValue ?? true
            return "query_category_inventory|arch=\(incArchived)\(revTag)"

        case "query_financial_summary":
            let preset = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "") ?? (call.arguments["start_iso"]?.stringValue != nil ? .custom : .thisMonth)
            let range = FinancialQueryService.resolveDateRange(
                preset: preset,
                customStartISO: call.arguments["start_iso"]?.stringValue,
                customEndISO: call.arguments["end_iso"]?.stringValue,
                monthYYYYMM: call.arguments["month_yyyy_mm"]?.stringValue,
                referenceDate: referenceDate,
                calendar: calendar
            )
            let rawCat = call.arguments["category"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let normCat = ignoredGenericCat.contains(rawCat) ? "" : rawCat
            let pm = call.arguments["payment_method"]?.stringValue?.lowercased() ?? ""
            let txType = call.arguments["transaction_type"]?.stringValue?.lowercased() ?? ""
            let kw = call.arguments["keyword"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let minAmt = call.arguments["min_amount"]?.decimalValue.map { "\($0)" } ?? ""
            let maxAmt = call.arguments["max_amount"]?.decimalValue.map { "\($0)" } ?? ""
            let sortLargest = call.arguments["sort_by_largest"]?.boolValue ?? false
            let offset = call.arguments["offset"]?.boundedIntValue(in: 0...10_000) ?? 0
            let limit = call.arguments["limit"]?.boundedIntValue(in: 1...FinancialQueryService.maxQueryRecordLimit) ?? 12
            let startISO = FinancialQueryService.isoDayString(range.start)
            let endISO = FinancialQueryService.isoDayString(range.displayEnd)
            let zeros = call.arguments["include_zero_categories"]?.boolValue ?? false
            return "query_financial_summary|zeros=\(zeros)|scope=personal|cur=INR|s=\(startISO)|e=\(endISO)|cat=\(normCat)|pm=\(pm)|t=\(txType)|kw=\(kw)|min=\(minAmt)|max=\(maxAmt)|big=\(sortLargest)|off=\(offset)|lim=\(limit)\(revTag)"

        case "generate_chart":
            let rawKind = call.arguments["chart_kind"]?.stringValue?.lowercased() ?? "category_breakdown"
            let normKind = (rawKind == "scenario_comparison") ? "plan_scenarios" : rawKind
            let rawStyle = call.arguments["style"]?.stringValue?.lowercased() ?? ""
            let normStyle: String
            switch rawStyle {
            case "donut", "doughnut", "pie", "circular", "ring", "circle":
                normStyle = "donut"
            case "line":
                normStyle = "line"
            case "area":
                normStyle = "area"
            case "bar":
                normStyle = "bar"
            default:
                normStyle = normKind == "cashflow_trend" ? "area" : "bar"
            }
            let preset = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "") ?? (call.arguments["start_iso"]?.stringValue != nil ? .custom : .thisMonth)
            let range = FinancialQueryService.resolveDateRange(
                preset: preset,
                customStartISO: call.arguments["start_iso"]?.stringValue,
                customEndISO: call.arguments["end_iso"]?.stringValue,
                monthYYYYMM: call.arguments["month_yyyy_mm"]?.stringValue,
                referenceDate: referenceDate,
                calendar: calendar
            )
            let startISO = FinancialQueryService.isoDayString(range.start)
            let endISO = FinancialQueryService.isoDayString(range.displayEnd)
            let rawCat = call.arguments["category"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            let normCat = ignoredGenericCat.contains(rawCat) ? "" : rawCat
            let cmpPreset = AIQueryPeriodPreset(rawValue: call.arguments["comparison_period"]?.stringValue ?? "") ?? .lastMonth
            let months = call.arguments["months_back"]?.boundedIntValue(in: 1...12) ?? 6
            let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...6) ?? 3
            let targetAmt = call.arguments["target_amount"]?.decimalValue.map { "\($0)" } ?? ""
            if normKind == "category_breakdown" {
                let query = AIToolCallPayload(name: "query_financial_summary", arguments: call.arguments)
                return "category|\(normStyle)|" + canonicalSignature(for: query, referenceDate: referenceDate,
                    financialDataRevision: financialDataRevision, calendar: calendar)
            }
            return "generate_chart|kind=\(normKind)|style=\(normStyle)|s=\(startISO)|e=\(endISO)|cmp=\(cmpPreset.rawValue)|cat=\(normCat)|mb=\(months)|hm=\(horizon)|ta=\(targetAmt)\(revTag)"

        case "compare_periods":
            let p1 = AIQueryPeriodPreset(rawValue: call.arguments["primary_period"]?.stringValue ?? "") ?? .thisMonth
            let p2 = AIQueryPeriodPreset(rawValue: call.arguments["comparison_period"]?.stringValue ?? "") ?? .lastMonth
            let r1 = FinancialQueryService.resolveDateRange(preset: p1, monthYYYYMM: call.arguments["primary_month_yyyy_mm"]?.stringValue, referenceDate: referenceDate, calendar: calendar)
            let r2 = FinancialQueryService.resolveDateRange(preset: p2, monthYYYYMM: call.arguments["comparison_month_yyyy_mm"]?.stringValue, referenceDate: referenceDate, calendar: calendar)
            return "compare_periods|\(FinancialQueryService.isoDayString(r1.start))..\(FinancialQueryService.isoDayString(r1.displayEnd))|\(FinancialQueryService.isoDayString(r2.start))..\(FinancialQueryService.isoDayString(r2.displayEnd))\(revTag)"

        case "analyze_spending_history":
            let months = call.arguments["months_back"]?.boundedIntValue(in: 1...12) ?? 6
            return "analyze_spending_history|mb=\(months)\(revTag)"

        case "forecast_spending":
            let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...6) ?? 3
            let cat = call.arguments["category"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return "forecast_spending|hm=\(horizon)|cat=\(cat)\(revTag)"

        case "query_friends":
            let friend = call.arguments["friend_name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
            return "query_friends|fn=\(friend)\(revTag)"

        default:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let argsString = (try? String(decoding: encoder.encode(call.arguments), as: UTF8.self)) ?? "{}"
            return "\(call.name)::\(argsString)"
        }
    }

    static func toolCatalogPrompt(privacy: AIPrivacySettings, mode: AIExecutionMode) -> String {
        guard privacy.allowFinancialDataAccess else {
            return "TOOLS: Financial tools are disabled by privacy settings. Answer without accessing user ledger data."
        }

        let writeSection: String
        if privacy.allowDraftPreparation {
            writeSection = """
            - prepare_transaction_draft(amount, type:"expense"|"income", category?, payment_method?:"upi"|"cash", note?, date_iso?)
            - prepare_edit_transaction_draft(transaction_id, new_amount?, new_category?, new_payment_method?, new_note?, new_date_iso?)
            - prepare_delete_transaction_draft(transaction_id)
            - prepare_friend_ledger_draft(friend_name, amount, kind:"receivable"|"payable"|"repayment_from_friend"|"repayment_to_friend", payment_method?:"upi"|"cash", note?, date_iso?)
            - prepare_budget_draft(amount, kind:"overall"|"category", category?, month_yyyy_mm?)
            """
        } else {
            writeSection = "(Draft creation tools are disabled in AI Privacy Settings.)"
        }

        let planLine = "- build_financial_plan(title, kind:\"savings_goal\"|\"budget_reduction\"|\"purchase_affordability\"|\"emergency_fund\"|\"friend_debt_repayment\"|\"category_rebalancing\", target_amount, horizon_months?, assumed_monthly_income?, expected_monthly_expenses?, additional_monthly_expense?, current_savings_available?, essential_categories?, discretionary_categories?)"

        let coreTools: String
        switch mode {
        case .chat:
            coreTools = """
            - query_financial_summary(period?, month_yyyy_mm?, category?, payment_method?, keyword?, limit?:int)
            - query_friends(friend_name?)
            """
        case .analysis:
            coreTools = """
            - get_financial_overview()
            - query_category_inventory(include_archived?:bool) [category names/counts ONLY; never spending amounts]
            - query_financial_summary(period?, month_yyyy_mm?, start_iso?, end_iso?, category?, payment_method?, transaction_type?, keyword?, min_amount?, max_amount?, sort_by_largest?:bool, limit?:int, offset?:int)
            - compare_periods(primary_period?, comparison_period?, primary_month_yyyy_mm?, comparison_month_yyyy_mm?)
            - analyze_spending_history(months_back?:int)
            - forecast_spending(horizon_months?:int, category?)
            - query_friends(friend_name?)
            - generate_chart(chart_kind:"category_breakdown"|"period_comparison"|"cashflow_trend"|"forecast"|"budget_usage"|"plan_scenarios", style?:"bar"|"donut"|"line"|"area", period?, month_yyyy_mm?, start_iso?, end_iso?, category?, horizon_months?:int, target_amount?, title?)
            """
        case .planning:
            coreTools = """
            - get_financial_overview()
            - query_category_inventory(include_archived?:bool) [category names/counts ONLY; never spending amounts]
            - query_financial_summary(period?, month_yyyy_mm?, start_iso?, end_iso?, category?)
            - analyze_spending_history(months_back?:int)
            - forecast_spending(horizon_months?:int, category?)
            \(planLine)
            - query_friends(friend_name?)
            - generate_chart(chart_kind, style?, period?, month_yyyy_mm?, start_iso?, end_iso?, horizon_months?:int, target_amount?, title?)
            """
        case .auto, .agent:
            coreTools = """
            - get_financial_overview()
            - query_category_inventory(include_archived?:bool) [category names/counts ONLY; never spending amounts]
            - query_financial_summary(period?, month_yyyy_mm?, start_iso?, end_iso?, category?, payment_method?, transaction_type?, keyword?, min_amount?, max_amount?, sort_by_largest?:bool, limit?:int, offset?:int)
            - compare_periods(primary_period?, comparison_period?, primary_month_yyyy_mm?, comparison_month_yyyy_mm?)
            - analyze_spending_history(months_back?:int)
            - forecast_spending(horizon_months?:int, category?)
            \(planLine)
            - query_friends(friend_name?)
            - generate_chart(chart_kind:"category_breakdown"|"period_comparison"|"cashflow_trend"|"forecast"|"budget_usage"|"plan_scenarios", style?:"bar"|"donut"|"line"|"area", period?, month_yyyy_mm?, start_iso?, end_iso?, category?, horizon_months?:int, target_amount?, title?)
            """
        }

        return """
        TOOL CALL FORMAT:
        - ONLY call a tool when the user asks about THEIR own PocketTrack data, charts, plans, or drafts.
        - For spending totals, category breakdowns, filtered category sums, or largest/biggest expense (sort_by_largest:true, transaction_type:"expense", limit:5), use query_financial_summary—NEVER query_category_inventory.
        - For casual greetings or general finance theory, reply directly in concise plain text WITHOUT `<tool_call>`.
        - When calling a tool, respond ONLY with `<tool_call>{"name": "TOOL_NAME", "arguments": { ... }}</tool_call>`.

        AVAILABLE TOOLS (\(mode.displayName)):
        \(coreTools)
        \(mode == .chat ? "" : writeSection)
        """
    }

    /// Rejects incompatible tool selections (e.g. category inventory chosen for spending totals/breakdowns) before execution.
    static func validateToolSuitability(
        call: AIToolCallPayload,
        userText: String
    ) -> String? {
        let lower = userText.lowercased()
        let asksSpendingOrAmounts = lower.range(
            of: #"\b(?:spend|spent|spending|expense|expenses|total|amount|how much|breakdown|by category|biggest|largest|highest|smallest|average|median|compare|income|cashflow)\b|₹"#,
            options: .regularExpression
        ) != nil
        let asksCategoryMetadata = lower.range(
            of: #"\b(?:how many (?:active |archived |unused )?categories|list categories|category (?:inventory|table|setup)|archived categories|unused categories)\b"#,
            options: .regularExpression
        ) != nil
        if call.name == "query_category_inventory" && asksSpendingOrAmounts && !asksCategoryMetadata {
            return "query_category_inventory only returns category table counts and definitions, not spending amounts. Use query_financial_summary instead."
        }
        return nil
    }

    static func execute(
        call: AIToolCallPayload,
        in context: ModelContext,
        privacy: AIPrivacySettings,
        isAppLocked: Bool,
        conversationAssumptions: AIPlanningAssumptions = .none,
        latestPlan: AIPlanGoal? = nil,
        authoritativeSnapshot: AIFinancialSnapshotQueryResult? = nil,
        includeTransactionListCard: Bool = false,
        referenceDate: Date = .now
    ) -> AIToolExecutionOutput {
        let startNs = DispatchTime.now().uptimeNanoseconds
        let argsJSON = encodeArgumentsJSON(call.arguments)

        if privacy.requireAppUnlockForAI && isAppLocked {
            return failureOutput(
                toolName: call.name,
                argsJSON: argsJSON,
                message: "PocketTrack is locked. Unlock the app before accessing financial data.",
                startNs: startNs
            )
        }

        guard privacy.allowFinancialDataAccess else {
            return failureOutput(
                toolName: call.name,
                argsJSON: argsJSON,
                message: "Financial data access is turned off in AI Privacy Settings.",
                startNs: startNs
            )
        }

        guard validPeriod(call) else {
            return failureOutput(toolName: call.name, argsJSON: argsJSON,
                message: "Invalid or conflicting dates. Specify a period or a single inclusive calendar range.", startNs: startNs)
        }

        do {
            switch call.name {
            case "get_financial_overview":
                let overview = try FinancialQueryService.queryFinancialOverview(
                    in: context,
                    referenceDate: referenceDate
                )
                let coverageText: String
                if let start = overview.dateCoverageStartISO, let end = overview.dateCoverageEndISO {
                    coverageText = "\(start) to \(end)"
                } else {
                    coverageText = "No transactions yet"
                }
                let card = AIFinancialSummaryCardData(
                    sourceResultID: overview.resultID,
                    title: "Complete Financial Overview",
                    periodLabel: coverageText,
                    metrics: [
                        AIMetricItem(label: "Personal Expenses", valueText: INRFormatter.string(from: overview.totalExpenses), tone: .negative),
                        AIMetricItem(label: "Personal Income", valueText: INRFormatter.string(from: overview.totalIncome), tone: .positive),
                        AIMetricItem(label: "Net Cashflow", valueText: INRFormatter.string(from: overview.netCashflow), tone: overview.netCashflow >= .zero ? .positive : .warning),
                        AIMetricItem(label: "Transactions", valueText: "\(overview.totalPersonalTransactions) (\(overview.expenseTransactionCount) exp / \(overview.incomeTransactionCount) inc)", tone: .neutral),
                        AIMetricItem(label: "Categories", valueText: "\(overview.categoryInventory.activeCategories) active / \(overview.categoryInventory.archivedCategories) archived", tone: .neutral),
                        AIMetricItem(label: "Friends & Budgets", valueText: "\(overview.totalFriendCount) friends • \(overview.budgetCount) budgets", tone: .neutral)
                    ],
                    footnote: "UPI: \(INRFormatter.string(from: overview.upiExpenses)) • Cash: \(INRFormatter.string(from: overview.cashExpenses)) • Owed to you: \(INRFormatter.string(from: overview.friendSummary.totalOwedToUser)) • You owe: \(INRFormatter.string(from: overview.friendSummary.totalUserOwes))"
                )
                let categoryMap = Dictionary(
                    overview.categoryBreakdown.map { ($0.name, $0.totalSpent) },
                    uniquingKeysWith: +
                )
                var verified: [Decimal] = [
                    overview.totalExpenses, overview.totalIncome, overview.netCashflow,
                    overview.upiExpenses, overview.cashExpenses, overview.averageExpense,
                    overview.friendSummary.totalOwedToUser, overview.friendSummary.totalUserOwes,
                    overview.friendSummary.netFriendBalance
                ]
                if let maxE = overview.largestExpense { verified.append(maxE) }
                if let minE = overview.smallestExpense { verified.append(minE) }
                verified.append(contentsOf: overview.categoryBreakdown.map(\.totalSpent))
                verified.append(contentsOf: overview.budgetStatuses.flatMap { [$0.limit, $0.spent, $0.remaining] })
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Overview: \(overview.totalPersonalTransactions) tx, \(overview.categoryInventory.totalCategories) categories, \(overview.budgetCount) budgets, \(overview.totalFriendCount) friends",
                    responseJSON: encodeCodableJSON(overview),
                    summaryCard: card,
                    verifiedNumbers: verified,
                    groundingFacts: AISemanticGroundingFacts(
                        totalExpenses: overview.totalExpenses,
                        totalIncome: overview.totalIncome,
                        netCashflow: overview.netCashflow,
                        upiExpenses: overview.upiExpenses,
                        cashExpenses: overview.cashExpenses,
                        matchingTransactionsCount: overview.totalPersonalTransactions,
                        categoryAmounts: categoryMap,
                        hasRecordedActualData: true,
                        hasProjectedForecastData: false,
                        friendOwedToUser: overview.friendSummary.totalOwedToUser,
                        friendUserOwes: overview.friendSummary.totalUserOwes,
                        periodStartISO: overview.dateCoverageStartISO,
                        periodEndISO: overview.dateCoverageEndISO,
                        periodLabel: "All Recorded History",
                        largestExpenseAmount: overview.largestExpense,
                        smallestExpenseAmount: overview.smallestExpense,
                        averageExpenseAmount: overview.averageExpense
                    ),
                    startNs: startNs
                )

            case "query_category_inventory":
                let includeArchived = call.arguments["include_archived"]?.boolValue ?? true
                let inventory = try FinancialQueryService.queryCategoryInventory(
                    in: context,
                    includeArchived: includeArchived
                )
                let card = AIFinancialSummaryCardData(
                    sourceResultID: inventory.resultID,
                    title: "Category Inventory",
                    periodLabel: "Stored Categories Database",
                    metrics: [
                        AIMetricItem(label: "Total Stored", valueText: "\(inventory.totalCategories)", tone: .neutral),
                        AIMetricItem(label: "Active / Archived", valueText: "\(inventory.activeCategories) / \(inventory.archivedCategories)", tone: .neutral),
                        AIMetricItem(label: "Expense / Income / Both", valueText: "\(inventory.expenseKindCount) / \(inventory.incomeKindCount) / \(inventory.bothKindCount)", tone: .neutral),
                        AIMetricItem(label: "Used / Unused", valueText: "\(inventory.usedCategoriesCount) / \(inventory.unusedCategoriesCount)", tone: .neutral)
                    ],
                    footnote: "Counts come directly from the Category table, not spending amounts."
                )
                // Keep AICategoryInventoryResult schema intact for AIRecordRead decoding while zeroing out
                // all-time spending totals so the LLM cannot misrepresent them as current-period expenses.
                let sanitizedInventory = AICategoryInventoryResult(
                    resultID: inventory.resultID,
                    financialDataRevision: inventory.financialDataRevision,
                    totalCategories: inventory.totalCategories,
                    activeCategories: inventory.activeCategories,
                    archivedCategories: inventory.archivedCategories,
                    expenseKindCount: inventory.expenseKindCount,
                    incomeKindCount: inventory.incomeKindCount,
                    bothKindCount: inventory.bothKindCount,
                    usedCategoriesCount: inventory.usedCategoriesCount,
                    unusedCategoriesCount: inventory.unusedCategoriesCount,
                    items: inventory.items.map {
                        AICategoryInventoryItem(
                            id: $0.id,
                            name: $0.name,
                            kind: $0.kind,
                            isArchived: $0.isArchived,
                            isDefault: $0.isDefault,
                            transactionCount: $0.transactionCount,
                            totalSpentAllTime: .zero,
                            totalIncomeAllTime: .zero
                        )
                    }
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "\(inventory.totalCategories) categories (\(inventory.activeCategories) active, \(inventory.archivedCategories) archived, \(inventory.usedCategoriesCount) used)",
                    responseJSON: encodeCodableJSON(sanitizedInventory),
                    summaryCard: card,
                    verifiedNumbers: [],
                    groundingFacts: AISemanticGroundingFacts(
                        hasRecordedActualData: false,
                        hasProjectedForecastData: false,
                        isCategoryInventoryOnly: true
                    ),
                    startNs: startNs
                )

            case "query_financial_summary":
                if let minVal = call.arguments["min_amount"], minVal.hasInvalidMonetaryInput {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid min_amount monetary argument.", startNs: startNs)
                }
                if let maxVal = call.arguments["max_amount"], maxVal.hasInvalidMonetaryInput {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid max_amount monetary argument.", startNs: startNs)
                }
                let preset = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "") ?? (call.arguments["start_iso"]?.stringValue != nil ? .custom : .thisMonth)
                let pm = call.arguments["payment_method"]?.stringValue.flatMap { PaymentMethod(rawValue: $0.lowercased()) }
                let txType = call.arguments["transaction_type"]?.stringValue.flatMap { TransactionType(rawValue: $0.lowercased()) }
                let defaultLim = includeTransactionListCard ? FinancialQueryService.maxQueryRecordLimit : 12
                let offset = call.arguments["offset"]?.boundedIntValue(in: 0...10_000) ?? 0
                let result = try FinancialQueryService.queryFinancialSummary(
                    in: context,
                    preset: preset,
                    customStartISO: call.arguments["start_iso"]?.stringValue,
                    customEndISO: call.arguments["end_iso"]?.stringValue,
                    monthYYYYMM: call.arguments["month_yyyy_mm"]?.stringValue,
                    categoryNameFilter: call.arguments["category"]?.stringValue,
                    paymentMethodFilter: pm,
                    transactionTypeFilter: txType,
                    searchKeyword: call.arguments["keyword"]?.stringValue,
                    minAmount: call.arguments["min_amount"]?.decimalValue,
                    maxAmount: call.arguments["max_amount"]?.decimalValue,
                    includeZeroCategories: call.arguments["include_zero_categories"]?.boolValue ?? false,
                    sortByLargestAmount: call.arguments["sort_by_largest"]?.boolValue ?? false,
                    limit: call.arguments["limit"]?.boundedIntValue(in: 1...FinancialQueryService.maxQueryRecordLimit) ?? defaultLim,
                    offset: offset,
                    referenceDate: referenceDate
                )
                let card = buildSummaryCard(from: result)
                let listCard: AITransactionListCardData? = includeTransactionListCard
                    ? AITransactionListCardData(
                        periodLabel: result.periodLabel,
                        financialScope: result.financialScope,
                        totalMatchingCount: result.matchingTransactionsCount,
                        totalExpensesFormatted: INRFormatter.string(from: result.totalExpenses),
                        totalIncomeFormatted: INRFormatter.string(from: result.totalIncome),
                        items: result.topTransactions
                    )
                    : nil
                let payloadJSON = encodeCodableJSON(result)
                let extendedStats = try FinancialQueryService.computeExtendedStatistics(
                    in: context,
                    preset: preset,
                    customStartISO: call.arguments["start_iso"]?.stringValue,
                    customEndISO: call.arguments["end_iso"]?.stringValue,
                    monthYYYYMM: call.arguments["month_yyyy_mm"]?.stringValue,
                    categoryNameFilter: call.arguments["category"]?.stringValue,
                    paymentMethodFilter: pm,
                    transactionTypeFilter: txType,
                    searchKeyword: call.arguments["keyword"]?.stringValue,
                    minAmount: call.arguments["min_amount"]?.decimalValue,
                    maxAmount: call.arguments["max_amount"]?.decimalValue,
                    referenceDate: referenceDate
                )
                var verifiedNums = collectVerifiedNumbers(from: result)
                if let maxExp = extendedStats.largestExpense?.amount { verifiedNums.append(maxExp) }
                if let minExp = extendedStats.smallestExpense?.amount { verifiedNums.append(minExp) }
                verifiedNums.append(extendedStats.averageExpense)
                if let medExp = extendedStats.medianExpense { verifiedNums.append(medExp) }

                let categoryMap = Dictionary(
                    result.categoryBreakdown.map { ($0.name, $0.totalSpent) },
                    uniquingKeysWith: +
                )
                let isSubsetFilter = (result.queryScope?.categoryFilter != nil)
                    || (result.queryScope?.paymentMethodFilter != nil)
                    || (result.queryScope?.searchKeyword != nil)
                    || (result.queryScope?.minAmount != nil)
                    || (result.queryScope?.maxAmount != nil)
                let grounding = AISemanticGroundingFacts(
                    totalExpenses: result.totalExpenses,
                    totalIncome: result.totalIncome,
                    netCashflow: result.netCashflow,
                    upiExpenses: result.upiExpenses,
                    cashExpenses: result.cashExpenses,
                    matchingTransactionsCount: result.matchingTransactionsCount,
                    categoryAmounts: categoryMap,
                    hasRecordedActualData: true,
                    hasProjectedForecastData: false,
                    friendOwedToUser: result.friendSummary.totalOwedToUser,
                    friendUserOwes: result.friendSummary.totalUserOwes,
                    isCategoryInventoryOnly: false,
                    isFilteredSubset: isSubsetFilter,
                    filteredCategoryName: result.queryScope?.categoryFilter,
                    filteredPaymentMethod: result.queryScope?.paymentMethodFilter,
                    filteredMerchantKeyword: result.queryScope?.searchKeyword,
                    transactionTypeFilter: result.queryScope?.transactionTypeFilter,
                    periodStartISO: result.startISO,
                    periodEndISO: result.endISO,
                    periodLabel: result.periodLabel,
                    largestExpenseAmount: extendedStats.largestExpense?.amount,
                    smallestExpenseAmount: extendedStats.smallestExpense?.amount,
                    averageExpenseAmount: extendedStats.averageExpense,
                    medianExpenseAmount: extendedStats.medianExpense
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "\(result.periodLabel): \(INRFormatter.string(from: result.totalExpenses)) expenses, \(INRFormatter.string(from: result.totalIncome)) income",
                    responseJSON: payloadJSON,
                    summaryCard: card,
                    transactionListCard: listCard,
                    snapshotResult: result,
                    verifiedNumbers: verifiedNums,
                    groundingFacts: grounding,
                    startNs: startNs
                )

            case "compare_periods":
                let p1 = AIQueryPeriodPreset(rawValue: call.arguments["primary_period"]?.stringValue ?? "") ?? .thisMonth
                let p2 = AIQueryPeriodPreset(rawValue: call.arguments["comparison_period"]?.stringValue ?? "") ?? .lastMonth
                let result = try FinancialQueryService.comparePeriods(
                    in: context,
                    primaryPreset: p1,
                    comparisonPreset: p2,
                    primaryMonthYYYYMM: call.arguments["primary_month_yyyy_mm"]?.stringValue,
                    comparisonMonthYYYYMM: call.arguments["comparison_month_yyyy_mm"]?.stringValue,
                    referenceDate: referenceDate
                )
                var verified: [Decimal] = [result.primaryIncome, result.primaryExpenses, result.comparisonIncome, result.comparisonExpenses, result.expenseDelta, result.incomeDelta]
                verified.append(contentsOf: result.categoryMovements.flatMap { [$0.primarySpent, $0.comparisonSpent, $0.delta] })
                if let pct = result.expenseDeltaPercent { verified.append(pct) }
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Compared \(result.primaryLabel) vs \(result.comparisonLabel)",
                    responseJSON: encodeCodableJSON(result),
                    verifiedNumbers: verified,
                    groundingFacts: AISemanticGroundingFacts(
                        totalExpenses: result.primaryExpenses,
                        totalIncome: result.primaryIncome,
                        netCashflow: result.primaryIncome - result.primaryExpenses,
                        hasRecordedActualData: true,
                        hasProjectedForecastData: false,
                        periodLabel: "\(result.primaryLabel) vs \(result.comparisonLabel)"
                    ),
                    startNs: startNs
                )

            case "analyze_spending_history":
                if let rawMonths = call.arguments["months_back"], rawMonths != .null, rawMonths.intValue == nil {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "months_back must be an integer between 1 and 12.", startNs: startNs)
                }
                let months = call.arguments["months_back"]?.boundedIntValue(in: 1...12) ?? 6
                let report = try FinancialAnalysisService.analyzeSpendingHistory(
                    in: context,
                    monthsBack: months,
                    referenceDate: referenceDate
                )
                var verified: [Decimal] = [
                    report.totalPeriodIncome, report.totalPeriodExpenses, report.overallSavingsRatePercent,
                    report.topCategorySharePercent, report.weekdayAverageSpendPerTx, report.weekendAverageSpendPerTx,
                    report.weekdayTotalSpend, report.weekendTotalSpend
                ]
                verified.append(contentsOf: report.monthlySeries.flatMap { [$0.income, $0.expenses, $0.netSavings] })
                verified.append(contentsOf: report.anomalies.map(\.amount))
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: report.dataSufficiencyNote,
                    responseJSON: encodeCodableJSON(report),
                    verifiedNumbers: verified,
                    groundingFacts: AISemanticGroundingFacts(
                        totalExpenses: report.totalPeriodExpenses,
                        totalIncome: report.totalPeriodIncome,
                        netCashflow: report.totalPeriodIncome - report.totalPeriodExpenses,
                        hasRecordedActualData: !report.monthlySeries.isEmpty,
                        hasProjectedForecastData: false
                    ),
                    startNs: startNs
                )

            case "forecast_spending":
                if let rawH = call.arguments["horizon_months"], rawH != .null, rawH.intValue == nil {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "horizon_months must be an integer between 1 and 6.", startNs: startNs)
                }
                let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...6) ?? 3
                let category = call.arguments["category"]?.stringValue
                let report = try FinancialForecastService.forecastSpending(
                    in: context,
                    horizonMonths: horizon,
                    categoryNameFilter: category,
                    referenceDate: referenceDate
                )
                let chart = AIChartService.buildForecastChart(from: report)
                var verified: [Decimal] = []
                verified.append(contentsOf: report.historicalPoints.flatMap { [$0.income, $0.expenses] })
                verified.append(contentsOf: report.projectedMonths.flatMap { [$0.expectedExpense, $0.conservativeExpense, $0.higherExpense, $0.expectedIncome] })
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Forecasted \(report.horizonMonths) month(s) (\(report.confidenceLabel))",
                    responseJSON: encodeCodableJSON(report),
                    chartSpec: chart,
                    verifiedNumbers: verified,
                    groundingFacts: AISemanticGroundingFacts(
                        totalExpenses: nil,
                        totalIncome: nil,
                        hasRecordedActualData: !report.historicalPoints.isEmpty,
                        hasProjectedForecastData: true
                    ),
                    startNs: startNs
                )

            case "build_financial_plan":
                let title = call.arguments["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "Financial Goal"
                let kind = AIPlanGoalKind(rawValue: call.arguments["kind"]?.stringValue ?? "") ?? .savingsGoal
                guard let targetAmt = call.arguments["target_amount"]?.decimalValue else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Provide a valid positive INR target_amount.", startNs: startNs)
                }
                if let rawH = call.arguments["horizon_months"], rawH != .null, !(1...60).contains(rawH.intValue ?? 0) {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "horizon_months must be an integer between 1 and 60.", startNs: startNs)
                }
                let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...60) ?? 6

                var callAssumptions = AIPlanningAssumptions()
                if let v = call.arguments["assumed_monthly_income"] {
                    guard v == .null || v.planningAmount != nil else {
                        return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid assumed_monthly_income amount. Previous planning assumptions remain unchanged.", startNs: startNs)
                    }
                    callAssumptions.assumedMonthlyIncome = v.planningAmount
                }
                if let v = call.arguments["expected_monthly_expenses"] {
                    guard v == .null || v.planningAmount != nil else {
                        return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid expected_monthly_expenses amount. Previous planning assumptions remain unchanged.", startNs: startNs)
                    }
                    callAssumptions.expectedMonthlyExpenses = v.planningAmount
                }
                if let v = call.arguments["additional_monthly_expense"] {
                    guard v == .null || v.planningAmount != nil else {
                        return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid additional_monthly_expense amount. Previous planning assumptions remain unchanged.", startNs: startNs)
                    }
                    callAssumptions.additionalMonthlyExpense = v.planningAmount
                }
                if let v = call.arguments["current_savings_available"] {
                    guard v == .null || v.planningAmount != nil else {
                        return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid current_savings_available amount. Previous planning assumptions remain unchanged.", startNs: startNs)
                    }
                    callAssumptions.currentSavingsAvailable = v.planningAmount
                }
                if let raw = call.arguments["essential_categories"]?.stringValue {
                    callAssumptions.essentialCategoryOverrides = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                if let raw = call.arguments["discretionary_categories"]?.stringValue {
                    callAssumptions.discretionaryCategoryOverrides = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
                }
                let mergedAssumptions = conversationAssumptions.applyingPatch(callAssumptions)

                let plan = try FinancialPlanningService.buildPlan(
                    in: context,
                    title: title,
                    kind: kind,
                    targetAmount: targetAmt,
                    horizonMonths: horizon,
                    assumptions: mergedAssumptions,
                    referenceDate: referenceDate
                )
                var verified: [Decimal] = [plan.targetAmount, plan.baselineMonthlyIncome, plan.baselineMonthlyExpense, plan.essentialMonthlyEstimate, plan.discretionaryMonthlyEstimate, plan.unclassifiedMonthlyEstimate]
                verified.append(contentsOf: plan.scenarios.flatMap { [$0.monthlyRequiredSaving, $0.monthlySurplusAfterGoal] })
                verified.append(contentsOf: plan.steps.compactMap(\.targetMonthlyDelta))
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Built \(plan.scenarios.count) scenario options for '\(plan.title)'",
                    responseJSON: encodeCodableJSON(plan),
                    planGoal: plan,
                    verifiedNumbers: verified,
                    startNs: startNs
                )

            case "query_friends":
                let items = try FinancialQueryService.friendDetails(in: context, friendNameQuery: call.arguments["friend_name"]?.stringValue)
                let verified = items.map { FinancialQueryService.absDecimal($0.netBalance) }
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Retrieved \(items.count) friend ledger record(s)",
                    responseJSON: encodeCodableJSON(items),
                    verifiedNumbers: verified,
                    startNs: startNs
                )

            case "generate_chart":
                let chartKind = call.arguments["chart_kind"]?.stringValue ?? "category_breakdown"
                let styleStr = call.arguments["style"]?.stringValue ?? "bar"
                let style: AIChartKind = switch styleStr {
                case "donut", "pie": .donut
                case "line": .line
                case "area": .area
                default: .bar
                }
                let chart: AIChartSpec
                var verified: [Decimal] = []
                var chartGrounding = AISemanticGroundingFacts.empty
                var chartSnapshot: AIFinancialSnapshotQueryResult?
                switch chartKind {
                case "plan_scenarios", "scenario_comparison":
                    if let targetAmt = call.arguments["target_amount"]?.decimalValue {
                        let title = call.arguments["title"]?.stringValue ?? "Financial Plan"
                        let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...60) ?? 6
                        let plan = try FinancialPlanningService.buildPlan(
                            in: context,
                            title: title,
                            kind: .savingsGoal,
                            targetAmount: targetAmt,
                            horizonMonths: horizon,
                            assumptions: conversationAssumptions,
                            referenceDate: referenceDate
                        )
                        chart = AIChartService.buildPlanScenarioChart(from: plan)
                        verified = plan.scenarios.flatMap { [$0.monthlyRequiredSaving, $0.monthlySurplusAfterGoal] }
                    } else if let latestPlan {
                        chart = AIChartService.buildPlanScenarioChart(from: latestPlan)
                        verified = latestPlan.scenarios.flatMap { [$0.monthlyRequiredSaving, $0.monthlySurplusAfterGoal] }
                    } else {
                        let fallbackPlan = try FinancialPlanningService.buildPlan(
                            in: context,
                            title: "Monthly Savings Scenarios",
                            kind: .savingsGoal,
                            targetAmount: 10_000,
                            horizonMonths: 6,
                            assumptions: conversationAssumptions,
                            referenceDate: referenceDate
                        )
                        chart = AIChartService.buildPlanScenarioChart(from: fallbackPlan)
                        verified = fallbackPlan.scenarios.flatMap { [$0.monthlyRequiredSaving, $0.monthlySurplusAfterGoal] }
                    }
                    chartGrounding = AISemanticGroundingFacts(hasRecordedActualData: false, hasProjectedForecastData: false)
                case "period_comparison":
                    let p1 = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "") ?? (call.arguments["start_iso"]?.stringValue != nil ? .custom : .thisMonth)
                    let p2 = AIQueryPeriodPreset(rawValue: call.arguments["comparison_period"]?.stringValue ?? "") ?? .lastMonth
                    let comp = try FinancialQueryService.comparePeriods(in: context, primaryPreset: p1, comparisonPreset: p2, referenceDate: referenceDate)
                    chart = AIChartService.buildMonthlyComparisonChart(from: comp)
                    verified = [comp.primaryIncome, comp.primaryExpenses, comp.comparisonIncome, comp.comparisonExpenses]
                    chartGrounding = AISemanticGroundingFacts(hasRecordedActualData: true, hasProjectedForecastData: false)
                case "cashflow_trend":
                    let months = call.arguments["months_back"]?.boundedIntValue(in: 1...12) ?? 6
                    let analysis = try FinancialAnalysisService.analyzeSpendingHistory(in: context, monthsBack: months, referenceDate: referenceDate)
                    chart = AIChartService.buildCashflowTrendChart(from: analysis, preferredKind: style)
                    verified = analysis.monthlySeries.flatMap { [$0.income, $0.expenses] }
                    chartGrounding = AISemanticGroundingFacts(hasRecordedActualData: true, hasProjectedForecastData: false)
                case "forecast":
                    let horizon = call.arguments["horizon_months"]?.boundedIntValue(in: 1...6) ?? 3
                    let forecast = try FinancialForecastService.forecastSpending(in: context, horizonMonths: horizon, categoryNameFilter: call.arguments["category"]?.stringValue, referenceDate: referenceDate)
                    chart = AIChartService.buildForecastChart(from: forecast)
                    verified = forecast.projectedMonths.flatMap { [$0.expectedExpense, $0.conservativeExpense, $0.higherExpense] }
                    chartGrounding = AISemanticGroundingFacts(hasRecordedActualData: !forecast.historicalPoints.isEmpty, hasProjectedForecastData: true)
                case "budget_usage":
                    let period = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "")
                        ?? (call.arguments["start_iso"]?.stringValue == nil ? .thisMonth : .custom)
                    let summary = try FinancialQueryService.queryFinancialSummary(in: context, preset: period,
                        customStartISO: call.arguments["start_iso"]?.stringValue, customEndISO: call.arguments["end_iso"]?.stringValue,
                        monthYYYYMM: call.arguments["month_yyyy_mm"]?.stringValue, referenceDate: referenceDate)
                    chart = AIChartService.buildBudgetProgressChart(from: summary)
                    verified = summary.budgetStatuses.flatMap { [$0.spent, $0.limit, $0.remaining] }
                    chartGrounding = AISemanticGroundingFacts(hasRecordedActualData: true, hasProjectedForecastData: false)
                default:
                    let preset = AIQueryPeriodPreset(rawValue: call.arguments["period"]?.stringValue ?? "") ?? (call.arguments["start_iso"]?.stringValue != nil ? .custom : .thisMonth)
                    let pm = call.arguments["payment_method"]?.stringValue.flatMap { PaymentMethod(rawValue: $0.lowercased()) }
                    let txType = call.arguments["transaction_type"]?.stringValue.flatMap { TransactionType(rawValue: $0.lowercased()) }
                    let customStart = call.arguments["start_iso"]?.stringValue
                    let customEnd = call.arguments["end_iso"]?.stringValue
                    let monthStr = call.arguments["month_yyyy_mm"]?.stringValue
                    let catFilter = call.arguments["category"]?.stringValue
                    let kw = call.arguments["keyword"]?.stringValue
                    let resolvedRange = FinancialQueryService.resolveDateRange(
                        preset: preset,
                        customStartISO: customStart,
                        customEndISO: customEnd,
                        monthYYYYMM: monthStr,
                        referenceDate: referenceDate
                    )
                    let targetStartISO = FinancialQueryService.isoDayString(resolvedRange.start)
                    let targetEndISO = FinancialQueryService.isoDayString(resolvedRange.displayEnd)
                    let summary: AIFinancialSnapshotQueryResult
                    if let authSnap = authoritativeSnapshot,
                       authSnap.startISO == targetStartISO,
                       authSnap.endISO == targetEndISO,
                       let scope = authSnap.queryScope, scope.isPersonalScope,
                       scope.categoryFilter == catFilter, scope.paymentMethodFilter == pm?.rawValue,
                       scope.transactionTypeFilter == txType?.rawValue, scope.searchKeyword == kw,
                       (scope.includeZeroCategories ?? false) == (call.arguments["include_zero_categories"]?.boolValue ?? false),
                       scope.minAmount == call.arguments["min_amount"]?.decimalValue,
                       scope.maxAmount == call.arguments["max_amount"]?.decimalValue {
                        // Reuse the exact authoritative dataset from query_financial_summary in this turn (Phase 7.2 §4).
                        summary = authSnap
                    } else {
                        summary = try FinancialQueryService.queryFinancialSummary(
                            in: context,
                            preset: preset,
                            customStartISO: customStart,
                            customEndISO: customEnd,
                            monthYYYYMM: monthStr,
                            categoryNameFilter: catFilter,
                            paymentMethodFilter: pm,
                            transactionTypeFilter: txType,
                            searchKeyword: kw,
                            minAmount: call.arguments["min_amount"]?.decimalValue,
                            maxAmount: call.arguments["max_amount"]?.decimalValue,
                            includeZeroCategories: call.arguments["include_zero_categories"]?.boolValue ?? false,
                            referenceDate: referenceDate
                        )
                    }
                    chartSnapshot = summary
                    chart = AIChartService.buildCategoryBreakdownChart(from: summary, preferredKind: style)
                    verified = collectVerifiedNumbers(from: summary)
                    let categoryMap = Dictionary(
                        summary.categoryBreakdown.map { ($0.name, $0.totalSpent) },
                        uniquingKeysWith: +
                    )
                    chartGrounding = AISemanticGroundingFacts(
                        totalExpenses: summary.totalExpenses,
                        totalIncome: summary.totalIncome,
                        netCashflow: summary.netCashflow,
                        upiExpenses: summary.upiExpenses,
                        cashExpenses: summary.cashExpenses,
                        matchingTransactionsCount: summary.matchingTransactionsCount,
                        categoryAmounts: categoryMap,
                        hasRecordedActualData: true,
                        hasProjectedForecastData: false,
                        friendOwedToUser: summary.friendSummary.totalOwedToUser,
                        friendUserOwes: summary.friendSummary.totalUserOwes
                    )
                }
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Generated chart '\(chart.title)' (\(chart.points.count) data points)",
                    responseJSON: encodeCodableJSON(chart),
                    chartSpec: chart,
                    snapshotResult: chartSnapshot,
                    verifiedNumbers: verified,
                    groundingFacts: chartGrounding,
                    startNs: startNs
                )

            case "prepare_transaction_draft":
                guard privacy.allowDraftPreparation else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: AIActionCommitError.draftPreparationDisabled.localizedDescription, startNs: startNs)
                }
                guard let amount = call.arguments["amount"]?.decimalValue else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Enter a valid positive INR amount (up to 2 decimal places).", startNs: startNs)
                }
                let type = (call.arguments["type"]?.stringValue?.lowercased() == "income") ? TransactionType.income : TransactionType.expense
                let method = call.arguments["payment_method"]?.stringValue.flatMap { PaymentMethod(rawValue: $0.lowercased()) } ?? .upi
                let date = call.arguments["date_iso"]?.stringValue.flatMap { FinancialQueryService.parseISODate($0) } ?? referenceDate
                let draft = try AITransactionDraftService.preparePersonalTransactionDraft(
                    amount: amount,
                    type: type,
                    paymentMethod: method,
                    categoryNameHint: call.arguments["category"]?.stringValue,
                    note: call.arguments["note"]?.stringValue ?? "",
                    date: date,
                    in: context
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Prepared \(draft.title) for user confirmation",
                    responseJSON: encodeCodableJSON(draft),
                    actionDraft: draft,
                    verifiedNumbers: [amount],
                    startNs: startNs
                )

            case "prepare_edit_transaction_draft":
                guard privacy.allowDraftPreparation else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: AIActionCommitError.draftPreparationDisabled.localizedDescription, startNs: startNs)
                }
                guard let idStr = call.arguments["transaction_id"]?.stringValue, let uuid = UUID(uuidString: idStr) else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Provide a valid transaction_id UUID from query_financial_summary.", startNs: startNs)
                }
                if let newAmtArg = call.arguments["new_amount"], newAmtArg.hasInvalidMonetaryInput {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Invalid new_amount value.", startNs: startNs)
                }
                let draft = try AITransactionDraftService.prepareEditTransactionDraft(
                    transactionID: uuid,
                    newAmount: call.arguments["new_amount"]?.decimalValue,
                    newPaymentMethod: call.arguments["new_payment_method"]?.stringValue.flatMap { PaymentMethod(rawValue: $0.lowercased()) },
                    newCategoryNameHint: call.arguments["new_category"]?.stringValue,
                    newNote: call.arguments["new_note"]?.stringValue,
                    newDate: call.arguments["new_date_iso"]?.stringValue.flatMap { FinancialQueryService.parseISODate($0) },
                    in: context
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Prepared edit review draft (not saved yet)",
                    responseJSON: encodeCodableJSON(draft),
                    actionDraft: draft,
                    verifiedNumbers: [],
                    startNs: startNs
                )

            case "prepare_delete_transaction_draft":
                guard privacy.allowDraftPreparation else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: AIActionCommitError.draftPreparationDisabled.localizedDescription, startNs: startNs)
                }
                guard let idStr = call.arguments["transaction_id"]?.stringValue, let uuid = UUID(uuidString: idStr) else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Provide a valid transaction_id UUID from query_financial_summary.", startNs: startNs)
                }
                let draft = try AITransactionDraftService.prepareDeleteTransactionDraft(transactionID: uuid, in: context)
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Prepared deletion confirmation prompt (not deleted yet)",
                    responseJSON: encodeCodableJSON(draft),
                    actionDraft: draft,
                    verifiedNumbers: [],
                    startNs: startNs
                )

            case "prepare_friend_ledger_draft":
                guard privacy.allowDraftPreparation else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: AIActionCommitError.draftPreparationDisabled.localizedDescription, startNs: startNs)
                }
                guard let friendName = call.arguments["friend_name"]?.stringValue,
                      !friendName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Specify which friend this entry belongs to.", startNs: startNs)
                }
                guard let amount = call.arguments["amount"]?.decimalValue else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Provide a valid positive INR amount.", startNs: startNs)
                }
                let kindStr = call.arguments["kind"]?.stringValue ?? "receivable"
                let kind = FriendLedgerEntryKind(rawValue: kindStr) ?? .receivable
                let method = call.arguments["payment_method"]?.stringValue.flatMap { PaymentMethod(rawValue: $0.lowercased()) } ?? .upi
                let date = call.arguments["date_iso"]?.stringValue.flatMap { FinancialQueryService.parseISODate($0) } ?? referenceDate
                let draft = try AITransactionDraftService.prepareFriendLedgerDraft(
                    friendNameQuery: friendName,
                    amount: amount,
                    ledgerKind: kind,
                    paymentMethod: method,
                    note: call.arguments["note"]?.stringValue ?? "",
                    date: date,
                    in: context
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Prepared friend ledger review card for \(friendName)",
                    responseJSON: encodeCodableJSON(draft),
                    actionDraft: draft,
                    verifiedNumbers: [amount],
                    startNs: startNs
                )

            case "prepare_budget_draft":
                guard privacy.allowDraftPreparation else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: AIActionCommitError.draftPreparationDisabled.localizedDescription, startNs: startNs)
                }
                guard let amount = call.arguments["amount"]?.decimalValue else {
                    return failureOutput(toolName: call.name, argsJSON: argsJSON, message: "Provide a valid positive monthly budget amount.", startNs: startNs)
                }
                let kind = (call.arguments["kind"]?.stringValue?.lowercased() == "category") ? BudgetKind.category : BudgetKind.overall
                let monthDate = call.arguments["month_yyyy_mm"]?.stringValue.flatMap { FinancialQueryService.parseYearMonth($0) } ?? referenceDate
                let draft = try AITransactionDraftService.prepareBudgetDraft(
                    amount: amount,
                    kind: kind,
                    categoryNameHint: call.arguments["category"]?.stringValue,
                    monthAnchorDate: monthDate,
                    in: context
                )
                return successOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    summary: "Prepared \(draft.title) for confirmation",
                    responseJSON: encodeCodableJSON(draft),
                    actionDraft: draft,
                    verifiedNumbers: [amount],
                    startNs: startNs
                )

            default:
                return failureOutput(
                    toolName: call.name,
                    argsJSON: argsJSON,
                    message: "Unsupported or disallowed tool '\(call.name)'.",
                    startNs: startNs
                )
            }
        } catch {
            return failureOutput(
                toolName: call.name,
                argsJSON: argsJSON,
                message: error.localizedDescription,
                startNs: startNs
            )
        }
    }

    // MARK: - Helpers

    private static func buildSummaryCard(from result: AIFinancialSnapshotQueryResult) -> AIFinancialSummaryCardData {
        let metrics: [AIMetricItem] = [
            AIMetricItem(label: "Personal Expenses", valueText: INRFormatter.string(from: result.totalExpenses), tone: .negative),
            AIMetricItem(label: "Personal Income", valueText: INRFormatter.string(from: result.totalIncome), tone: .positive),
            AIMetricItem(label: "Net Cashflow", valueText: INRFormatter.string(from: result.netCashflow), tone: result.netCashflow >= .zero ? .positive : .warning),
            AIMetricItem(label: "UPI vs Cash", valueText: "\(INRFormatter.string(from: result.upiExpenses)) / \(INRFormatter.string(from: result.cashExpenses))", tone: .neutral)
        ]

        var footnoteParts = ["\(result.matchingTransactionsCount) matching transaction(s)"]
        if let scope = result.queryScope, scope.hasNarrowingFilters {
            footnoteParts.append(contentsOf: [scope.categoryFilter, scope.paymentMethodFilter?.uppercased(),
                scope.transactionTypeFilter, scope.searchKeyword, scope.minAmount.map { "≥ ₹\($0)" },
                scope.maxAmount.map { "≤ ₹\($0)" }].compactMap { $0 })
        }
        if let budgetNote = result.budgetScopeNote {
            footnoteParts.append(budgetNote)
        }
        if result.friendSummary.unsettledCount > 0 {
            footnoteParts.append("\(result.friendSummary.unsettledCount) unsettled friend(s) tracked separately")
        }

        return AIFinancialSummaryCardData(
            sourceResultID: result.resultID,
            title: "Verified Cashflow Summary",
            periodLabel: result.periodLabel,
            metrics: metrics,
            footnote: footnoteParts.joined(separator: " • ")
        )
    }

    private static func collectVerifiedNumbers(from result: AIFinancialSnapshotQueryResult) -> [Decimal] {
        var nums: [Decimal] = [
            result.totalIncome,
            result.totalExpenses,
            result.netCashflow,
            result.savingsRatePercent,
            result.averageDailySpending,
            result.upiExpenses,
            result.cashExpenses,
            result.friendSummary.totalOwedToUser,
            result.friendSummary.totalUserOwes,
            result.friendSummary.netFriendBalance
        ]
        nums.append(contentsOf: result.categoryBreakdown.map(\.totalSpent))
        nums.append(contentsOf: result.topTransactions.map(\.amount))
        nums.append(contentsOf: result.budgetStatuses.flatMap { [$0.limit, $0.spent, $0.remaining] })
        return nums
    }

    private static func successOutput(
        toolName: String,
        argsJSON: String,
        summary: String,
        responseJSON: String,
        summaryCard: AIFinancialSummaryCardData? = nil,
        chartSpec: AIChartSpec? = nil,
        transactionListCard: AITransactionListCardData? = nil,
        planGoal: AIPlanGoal? = nil,
        actionDraft: AIPendingActionDraft? = nil,
        snapshotResult: AIFinancialSnapshotQueryResult? = nil,
        verifiedNumbers: [Decimal],
        groundingFacts: AISemanticGroundingFacts = .empty,
        startNs: UInt64
    ) -> AIToolExecutionOutput {
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        return AIToolExecutionOutput(
            toolRecord: AIToolCallRecord(
                id: UUID(),
                toolName: toolName,
                argumentsJSON: argsJSON,
                succeeded: true,
                summaryText: summary,
                durationMs: elapsedMs
            ),
            responseJSONForLLM: responseJSON,
            summaryCard: summaryCard,
            chartSpec: chartSpec,
            transactionListCard: transactionListCard,
            planGoal: planGoal,
            actionDraft: actionDraft,
            snapshotResult: snapshotResult,
            verifiedNumericValues: verifiedNumbers,
            groundingFacts: groundingFacts,
            usedFinancialData: true,
            isReadOnlyCacheable: readOnlyTools.contains(toolName)
        )
    }

    private static func failureOutput(
        toolName: String,
        argsJSON: String,
        message: String,
        startNs: UInt64
    ) -> AIToolExecutionOutput {
        let elapsedMs = Int((DispatchTime.now().uptimeNanoseconds - startNs) / 1_000_000)
        let payload = "{\"error\": \"\(message.replacingOccurrences(of: "\"", with: "'"))\"}"
        return AIToolExecutionOutput(
            toolRecord: AIToolCallRecord(
                id: UUID(),
                toolName: toolName,
                argumentsJSON: argsJSON,
                succeeded: false,
                summaryText: message,
                durationMs: elapsedMs
            ),
            responseJSONForLLM: payload,
            summaryCard: nil,
            chartSpec: nil,
            planGoal: nil,
            actionDraft: nil,
            verifiedNumericValues: [],
            usedFinancialData: false
        )
    }

    private static func encodeArgumentsJSON(_ args: [String: AnyCodableValue]) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(args),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return str
    }

    private static func encodeCodableJSON<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(value),
              let str = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        if str.count > 6_000 {
            return String(str.prefix(6_000))
        }
        return str
    }
}
