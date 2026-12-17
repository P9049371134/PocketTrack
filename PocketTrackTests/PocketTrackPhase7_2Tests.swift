//
//  PocketTrackPhase7_2Tests.swift
//  PocketTrackTests
//
//  Focused deterministic automated regression tests for Phase 7.2:
//  - Canonical query scope parity (relative this_month vs explicit 2026-12)
//  - Summary & category chart reconciliation + conflict detection
//  - Failed tool results never becoming financial facts or mutating memory
//  - Structured hypothetical planning memory & partial updates (₹25,000 -> ₹13,000, ₹15,000 unchanged, -₹2,000 / ₹2,000 shortfall)
//  - build_financial_plan distinct expected_monthly_expenses vs additional_monthly_expense & failed-arg preservation
//  - Capability truthfulness checks & false inability rejection
//  - Incomplete question routing & context isolation
//  - Backward-compatible AIPlanningAssumptions Codable decoding
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct PocketTrackPhase7_2Tests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    private func makeFixedDecember2026Date(calendar: Calendar = .current) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 0)) ?? .now
    }

    private func seedSixCategoryDecember2026(in context: ModelContext, calendar: Calendar = .current) throws {
        let cats = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        func cat(_ needle: String) -> PocketTrack.Category {
            cats.first { $0.name.localizedCaseInsensitiveContains(needle) } ?? cats[0]
        }

        let breakdown: [(PocketTrack.Category, [Int], String)] = [
            (cat("Food"), [150, 125, 110, 95, 85, 70], "Meal"),
            (cat("Transport"), [140, 120, 104, 80, 60], "Ride"),
            (cat("Grocer"), [62, 50, 40], "Groceries"),
            (cat("Bills"), [60, 40, 30], "Utility"),
            (cat("Other"), [20, 10], "Misc"),
            (cat("Shopping"), [5], "Item")
        ]

        var dayOffset = 1
        for (category, amounts, notePrefix) in breakdown {
            for amount in amounts {
                let txDate = calendar.date(from: DateComponents(year: 2026, month: 12, day: min(dayOffset, 13), hour: 12)) ?? .now
                let tx = Transaction(
                    amount: Decimal(amount),
                    type: .expense,
                    paymentMethod: .upi,
                    category: category,
                    note: "\(notePrefix) \(dayOffset)",
                    date: txDate
                )
                context.insert(tx)
                dayOffset = (dayOffset % 13) + 1
            }
        }
        try context.save()
    }

    @Test("Relative this_month and explicit 2026-12 queries return identical reconciled totals")
    func relativeAndExplicitDecember2026Match() throws {
        let container = try makeInMemoryContainer()
        let cal = Calendar.current
        let fixedNow = makeFixedDecember2026Date(calendar: cal)
        try seedSixCategoryDecember2026(in: container.mainContext, calendar: cal)

        let relative = try FinancialQueryService.queryFinancialSummary(
            in: container.mainContext,
            preset: .thisMonth,
            referenceDate: fixedNow,
            calendar: cal
        )
        let explicit = try FinancialQueryService.queryFinancialSummary(
            in: container.mainContext,
            preset: .custom,
            monthYYYYMM: "2026-12",
            referenceDate: fixedNow,
            calendar: cal
        )

        #expect(relative.totalExpenses == Decimal(1456))
        #expect(explicit.totalExpenses == Decimal(1456))
        #expect(relative.totalIncome == .zero)
        #expect(explicit.totalIncome == .zero)
        #expect(relative.netCashflow == Decimal(-1456))
        #expect(explicit.netCashflow == Decimal(-1456))
        #expect(relative.matchingTransactionsCount == 20)
        #expect(explicit.matchingTransactionsCount == 20)
        #expect(relative.upiExpenses == Decimal(1456))
        #expect(relative.cashExpenses == .zero)
        #expect(relative.categoryBreakdown.count == 6)
        #expect(relative.categoryBreakdown.reduce(Decimal.zero) { $0 + $1.totalSpent } == Decimal(1456))
        #expect(relative.queryScope?.startISO == explicit.queryScope?.startISO)
        #expect(relative.queryScope?.endISO == explicit.queryScope?.endISO)
        #expect(relative.queryScope?.dataRevision == explicit.queryScope?.dataRevision)
    }

    @Test("Chart tool reuses authoritative summary snapshot for matching scope")
    func summaryAndCategoryChartShareAuthoritativeDataset() throws {
        let container = try makeInMemoryContainer()
        let cal = Calendar.current
        let fixedNow = makeFixedDecember2026Date(calendar: cal)
        try seedSixCategoryDecember2026(in: container.mainContext, calendar: cal)

        let privacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        let summaryCall = AIToolCallPayload(name: "query_financial_summary", arguments: ["period": .string("this_month")])
        let summaryOut = AIToolRegistry.execute(
            call: summaryCall,
            in: container.mainContext,
            privacy: privacy,
            isAppLocked: false,
            referenceDate: fixedNow
        )

        #expect(summaryOut.toolRecord.succeeded)
        #expect(summaryOut.snapshotResult?.totalExpenses == Decimal(1456))

        let chartCall = AIToolCallPayload(
            name: "generate_chart",
            arguments: ["chart_kind": .string("category_breakdown"), "style": .string("bar"), "period": .string("this_month")]
        )
        let chartOut = AIToolRegistry.execute(
            call: chartCall,
            in: container.mainContext,
            privacy: privacy,
            isAppLocked: false,
            authoritativeSnapshot: summaryOut.snapshotResult,
            referenceDate: fixedNow
        )

        #expect(chartOut.toolRecord.succeeded)
        #expect(chartOut.chartSpec?.sourceResultID == summaryOut.snapshotResult?.resultID)
        let chartSum = chartOut.chartSpec?.points.reduce(Decimal.zero) { $0 + $1.value } ?? .zero
        #expect(chartSum == Decimal(1456))
        #expect(chartOut.groundingFacts.totalExpenses == Decimal(1456))
    }

    @Test("Deterministic fallback rejects contradictory zero summary paired with nonzero categories")
    func deterministicFallbackReportsConflictInsteadOfZeroSummary() {
        let conflictingFacts = AISemanticGroundingFacts(
            totalExpenses: .zero,
            totalIncome: .zero,
            netCashflow: .zero,
            matchingTransactionsCount: 0,
            categoryAmounts: ["Food & Dining": Decimal(635), "Transport": Decimal(504)],
            hasRecordedActualData: true,
            requestedMetrics: [.income, .expenses, .netCashflow]
        )

        #expect(AIResponseValidator.hasCategoryTotalConflict(facts: conflictingFacts))
        let fallback = AIResponseValidator.buildDeterministicGroundedFallback(
            facts: conflictingFacts,
            periodLabel: "December 2026",
            suppressedInvalidProse: true
        )
        #expect(fallback.localizedCaseInsensitiveContains("conflicted"))
        #expect(!fallback.contains("Total Expenses: ₹0"))
    }

    @Test("Failed tool execution returns failure record and never sets zero-value financial facts")
    func failedToolDoesNotProduceVerifiedFinancialFacts() throws {
        let container = try makeInMemoryContainer()
        let privacy = AIPrivacySettings(allowFinancialDataAccess: false, allowDraftPreparation: false)
        let call = AIToolCallPayload(name: "query_financial_summary", arguments: ["period": .string("this_month")])
        let out = AIToolRegistry.execute(call: call, in: container.mainContext, privacy: privacy, isAppLocked: false)

        #expect(!out.toolRecord.succeeded)
        #expect(!out.usedFinancialData)
        #expect(out.summaryCard == nil)
        #expect(out.verifiedNumericValues.isEmpty)
        #expect(out.groundingFacts.totalExpenses == nil)
    }

    @Test("Hypothetical planning memory supports setup, partial income update, original tracking, and shortfall")
    func hypotheticalPlanningPartialUpdatePreservesExpensesAndOriginalIncome() {
        let initialText = "Assume my monthly income is ₹25,000 and my monthly expenses are ₹15,000. Remember these as hypothetical planning assumptions, not actual transactions."
        let initialPatch = AIContextBuilder.extractNLPlanningAssumptions(from: initialText)
        let initialState = AIPlanningAssumptions.none.applyingPatch(initialPatch)

        #expect(initialState.assumedMonthlyIncome == Decimal(25_000))
        #expect(initialState.expectedMonthlyExpenses == Decimal(15_000))
        #expect(initialState.hypotheticalNetCashflow == Decimal(10_000))
        #expect(initialState.hypotheticalSavingsSurplus == Decimal(10_000))
        #expect(initialState.hypotheticalMonthlyShortfall == .zero)

        let updateText = "Change my expected monthly income to ₹13,000. Keep my expenses unchanged."
        let updatePatch = AIContextBuilder.extractNLPlanningAssumptions(from: updateText)
        let updatedState = initialState.applyingPatch(updatePatch)

        #expect(updatedState.originalAssumedMonthlyIncome == Decimal(25_000))
        #expect(updatedState.assumedMonthlyIncome == Decimal(13_000))
        #expect(updatedState.expectedMonthlyExpenses == Decimal(15_000))
        #expect(updatedState.hypotheticalNetCashflow == Decimal(-2_000))
        #expect(updatedState.hypotheticalSavingsSurplus == .zero)
        #expect(updatedState.hypotheticalMonthlyShortfall == Decimal(2_000))

        let reply = AIContextBuilder.buildHypotheticalAssumptionReply(
            assumptions: updatedState,
            isUpdate: true,
            includeOriginalIncome: true
        )
        #expect(reply.contains("₹25,000"))
        #expect(reply.contains("₹13,000"))
        #expect(reply.contains("₹15,000"))
        #expect(reply.contains("-₹2,000"))
        #expect(reply.contains("₹2,000"))
    }

    @Test("Failed build_financial_plan arguments preserve prior planning memory completely")
    func failedPlanningToolNeverMutatesConversationMemory() throws {
        let container = try makeInMemoryContainer()
        let initial = AIPlanningAssumptions(
            assumedMonthlyIncome: Decimal(25_000),
            expectedMonthlyExpenses: Decimal(15_000)
        )
        let memory = AIConversationMemorySummary(planningAssumptions: initial)
        let badCall = AIToolCallPayload(
            name: "build_financial_plan",
            arguments: [
                "title": .string("Broken Plan"),
                "target_amount": .number(50_000),
                "assumed_monthly_income": .number(13_000),
                "additional_monthly_expense": .string("not-a-number")
            ]
        )
        let privacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        let out = AIToolRegistry.execute(
            call: badCall,
            in: container.mainContext,
            privacy: privacy,
            isAppLocked: false,
            conversationAssumptions: initial
        )

        #expect(!out.toolRecord.succeeded)
        #expect(out.toolRecord.summaryText.contains("unchanged"))

        let updatedMemory = AIContextBuilder.updateMemorySummary(
            existing: memory,
            userText: "run plan",
            assistantReply: "error",
            toolRecords: [out.toolRecord],
            privacy: AIPrivacySettings(allowFinancialDataAccess: true, saveConversationSummaries: true)
        )
        #expect(updatedMemory.planningAssumptions.assumedMonthlyIncome == Decimal(25_000))
        #expect(updatedMemory.planningAssumptions.expectedMonthlyExpenses == Decimal(15_000))
        #expect(!updatedMemory.recentGoalTitles.contains("Broken Plan"))
    }

    @Test("Hypothetical planning updates never create real SwiftData ledger transactions")
    func hypotheticalPlanningNeverCreatesLedgerTransactions() async throws {
        let container = try makeInMemoryContainer()
        let beforeCount = try container.mainContext.fetchCount(FetchDescriptor<Transaction>())

        let conv = AIConversation(mode: .auto)
        let decision = await AIRequestRouter.route(
            userText: "Assume my monthly income is ₹25,000 and my monthly expenses are ₹15,000.",
            conversation: conv,
            privacy: AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        )

        if case .hypotheticalPlanningUpdate(let patch, _, _) = decision {
            #expect(patch.assumedMonthlyIncome == Decimal(25_000))
            #expect(patch.expectedMonthlyExpenses == Decimal(15_000))
        } else {
            Issue.record("Expected hypotheticalPlanningUpdate route, got \(decision)")
        }

        let afterCount = try container.mainContext.fetchCount(FetchDescriptor<Transaction>())
        #expect(beforeCount == afterCount)
    }

    @Test("Capability validator rejects fabricated bank transfer and false inability claims")
    func capabilityValidatorRejectsFabricatedExternalActions() {
        let bankClaim = AIResponseValidator.validateFinalAnswer(
            rawText: "PocketTrack can automatically transfer money from your bank account into savings every month.",
            usedFinancialData: false,
            verifiedNumbers: [],
            toolSummariesPresent: false,
            allowFinancialDataAccess: true
        )
        #expect(!bankClaim.passesStrictGrounding)

        let inabilityClaim = AIResponseValidator.validateFinalAnswer(
            rawText: "I cannot access your financial data and can only write code to generate charts.",
            usedFinancialData: false,
            verifiedNumbers: [],
            toolSummariesPresent: false,
            allowFinancialDataAccess: true
        )
        #expect(!inabilityClaim.passesStrictGrounding)
    }

    @Test("Incomplete question routes to general conversation without financial DB context")
    func incompleteQuestionRoutesWithoutPersonalFinancialReads() async {
        var conv = AIConversation(mode: .auto)
        conv.messages.append(
            AIChatMessage(role: .assistant, content: "December spending was ₹1,456.", usedFinancialData: true)
        )
        let decision = await AIRequestRouter.route(
            userText: "What is your...",
            conversation: conv,
            privacy: AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        )
        guard case .generalConversation = decision else {
            Issue.record("Expected generalConversation route for incomplete fragment, got \(decision)")
            return
        }
    }

    @Test("Backward-compatible AIPlanningAssumptions decodes legacy Phase 7 JSON cleanly")
    func legacyPlanningAssumptionsDecodeCleanly() throws {
        let legacyJSON = #"{"assumedMonthlyIncome":50000,"additionalMonthlyExpense":2500,"essentialCategoryOverrides":["Rent"],"discretionaryCategoryOverrides":[]}"#
        let decoded = try JSONDecoder().decode(AIPlanningAssumptions.self, from: Data(legacyJSON.utf8))
        #expect(decoded.assumedMonthlyIncome == Decimal(50_000))
        #expect(decoded.additionalMonthlyExpense == Decimal(2_500))
        #expect(decoded.originalAssumedMonthlyIncome == nil)
        #expect(decoded.expectedMonthlyExpenses == nil)
        #expect(decoded.currentSavingsAvailable == nil)
    }
}
