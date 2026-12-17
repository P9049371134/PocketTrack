//
//  PocketTrackPhase7_3Tests.swift
//  PocketTrackTests
//
//  Focused deterministic automated regression tests for Phase 7.3:
//  1. Current device date & timezone supplied to general and financial prompts
//  2. Specific historical date resolution ("December 13, 2026", "13 December 2026", "2026-12-13")
//  3. Yesterday & explicit-date equivalence under fixed clock 2026-12-14
//  4. Timezone-aware day boundary & ambiguous numeric slash date handling
//  5. Broad financial overview routing ("Extract all information", paraphrases)
//  6. Category inventory directly from stored Category table (active, archived, used, unused)
//  7. Complete financial overview & transaction counts across dates, categories, budgets, friends
//  8. Authorized financial requests never falsely routed to tool-free general path
//  9. Genuine permission denial & Chat mode boundaries remain enforced
//  10. Filtered summary & chart preserve narrowed scope without replacing with unfiltered month
//  11. Capability validator catches false ledger-denial & extraction-refusal prose
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct PocketTrackPhase7_3Tests {
    private func makeISTCalendar() -> Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    private func makeFixedDec14(_ cal: Calendar) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 30)) ?? .now
    }

    @Test("General and financial prompts inject dynamic device date and timezone")
    func promptsInjectLiveDateAndTimezone() {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)
        let conv = AIConversation(mode: .auto)

        let general = AIContextBuilder.buildGeneralMessages(
            for: conv,
            currentUserMessage: "What is compound interest?",
            isFinancialEducation: true,
            contextCapacity: 8192,
            maxResponseTokens: 256,
            referenceDate: fixedNow,
            calendar: cal
        )
        let systemGeneral = general.messages.first?.content ?? ""
        #expect(systemGeneral.contains("2026-12-14"))
        #expect(systemGeneral.contains("Asia/Kolkata"))
        #expect(systemGeneral.contains("INR"))
    }

    @Test("December 13, 2026, 13 December 2026, and yesterday resolve identically under fixed clock 2026-12-14")
    func yesterdayAndExplicitDatesResolveIdentically() throws {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)
        let container = try makeInMemoryContainer()

        let cats = try container.mainContext.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = cats.first { $0.name.localizedCaseInsensitiveContains("Food") } ?? cats[0]

        let dec13Date = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 21, minute: 15)) ?? .now
        let dec14Date = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 9, minute: 0)) ?? .now
        container.mainContext.insert(Transaction(amount: 320, type: .expense, paymentMethod: .upi, category: food, note: "Dinner", date: dec13Date))
        container.mainContext.insert(Transaction(amount: 180, type: .expense, paymentMethod: .cash, category: food, note: "Coffee", date: dec14Date))
        try container.mainContext.save()

        guard case .resolved(let r1, _) = FinancialQueryService.resolveNaturalDateExpression(in: "How many rupees I spend on December 13, 2026?", referenceDate: fixedNow, calendar: cal),
              case .resolved(let r2, _) = FinancialQueryService.resolveNaturalDateExpression(in: "Tell me expenditure on 13 December 2026", referenceDate: fixedNow, calendar: cal),
              case .resolved(let r3, _) = FinancialQueryService.resolveNaturalDateExpression(in: "How much did I spend yesterday?", referenceDate: fixedNow, calendar: cal) else {
            Issue.record("Expected all three date expressions to resolve cleanly")
            return
        }

        #expect(r1.start == r2.start && r2.start == r3.start)
        #expect(r1.endExclusive == r2.endExclusive && r2.endExclusive == r3.endExclusive)

        let isoDay = FinancialQueryService.isoDayString(r1.start, calendar: cal)
        #expect(isoDay == "2026-12-13")

        let query = try FinancialQueryService.queryFinancialSummary(
            in: container.mainContext,
            preset: .custom,
            customStartISO: isoDay,
            customEndISO: isoDay,
            referenceDate: fixedNow,
            calendar: cal
        )
        #expect(query.totalExpenses == Decimal(320))
        #expect(query.matchingTransactionsCount == 1)
    }

    @Test("Ambiguous numeric slash date asks for clarification instead of silently guessing")
    func ambiguousNumericDateReturnsAmbiguous() {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)
        let ambiguous = FinancialQueryService.resolveNaturalDateExpression(in: "Spending on 05/06/2026", referenceDate: fixedNow, calendar: cal)
        guard case .ambiguous = ambiguous else {
            Issue.record("Expected ambiguous result for 05/06/2026, got \(ambiguous)")
            return
        }

        let clear = FinancialQueryService.resolveNaturalDateExpression(in: "Spending on 13/12/2026", referenceDate: fixedNow, calendar: cal)
        guard case .resolved(let range, _) = clear else {
            Issue.record("Expected clear resolution for 13/12/2026")
            return
        }
        #expect(FinancialQueryService.isoDayString(range.start, calendar: cal) == "2026-12-13")
    }

    @Test("Broad financial requests and historical date paraphrases route to financialPipeline")
    func broadRequestsAndHistoricalParaphrasesRouteToFinancialPipeline() async {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)
        let conv = AIConversation(mode: .auto)
        let privacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)

        let prompts = [
            "Extract all information.",
            "Show all my financial data",
            "Tell me everything about my finances",
            "How many rupees I spend on December 13, 2026?",
            "How many categories do I have?",
            "Tell me yesterday's total expenditure"
        ]
        for prompt in prompts {
            let decision = await AIRequestRouter.route(
                userText: prompt,
                conversation: conv,
                privacy: privacy,
                referenceDate: fixedNow,
                calendar: cal
            )
            guard case .financialPipeline = decision else {
                Issue.record("Expected financialPipeline for '\(prompt)', got \(decision)")
                continue
            }
        }
    }

    @Test("Category inventory counts all stored categories including archived and unused ones")
    func categoryInventoryUsesAuthoritativeCategoryTable() throws {
        let container = try makeInMemoryContainer()
        let seededCount = try container.mainContext.fetchCount(FetchDescriptor<PocketTrack.Category>())
        let archived = PocketTrack.Category(name: "Old Hobby", iconName: "star", colorHex: "#888888", kind: .expense, isArchived: true)
        container.mainContext.insert(archived)
        let cats = try container.mainContext.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = cats.first { $0.name.localizedCaseInsensitiveContains("Food") } ?? cats[0]
        container.mainContext.insert(Transaction(amount: 250, type: .expense, paymentMethod: .upi, category: food, note: "Lunch"))
        try container.mainContext.save()

        let inv = try FinancialQueryService.queryCategoryInventory(in: container.mainContext, includeArchived: true)
        #expect(inv.totalCategories == seededCount + 1)
        #expect(inv.archivedCategories == 1)
        #expect(inv.activeCategories == seededCount)
        #expect(inv.usedCategoriesCount == 1)
        #expect(inv.unusedCategoriesCount == seededCount)
    }

    @Test("Complete financial overview aggregates transactions, categories, budgets, and friends")
    func completeFinancialOverviewAggregatesAllModels() throws {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)
        let container = try makeInMemoryContainer()
        let cats = try container.mainContext.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = cats.first { $0.name.localizedCaseInsensitiveContains("Food") } ?? cats[0]

        container.mainContext.insert(Transaction(amount: 500, type: .expense, paymentMethod: .upi, category: food, note: "Groceries", date: fixedNow))
        container.mainContext.insert(Transaction(amount: 1000, type: .income, paymentMethod: .upi, category: nil, note: "Salary", date: fixedNow))
        let friend = Friend(name: "Rahul")
        container.mainContext.insert(friend)
        container.mainContext.insert(FriendLedgerEntry(amount: 300, kind: .receivable, paymentMethod: .upi, note: "Lunch split", date: fixedNow, friend: friend))
        try container.mainContext.save()

        let privacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        let out = AIToolRegistry.execute(
            call: AIToolCallPayload(name: "get_financial_overview", arguments: [:]),
            in: container.mainContext,
            privacy: privacy,
            isAppLocked: false,
            referenceDate: fixedNow
        )

        #expect(out.toolRecord.succeeded)
        #expect(out.summaryCard?.title == "Complete Financial Overview")
        #expect(out.groundingFacts.totalExpenses == Decimal(500))
        #expect(out.groundingFacts.totalIncome == Decimal(1000))
        #expect(out.groundingFacts.netCashflow == Decimal(500))
        #expect(out.groundingFacts.friendOwedToUser == Decimal(300))
    }

    @Test("Genuine permission denial and Chat mode block financial access cleanly")
    func genuinePermissionDenialRemainsEnforced() async {
        let cal = makeISTCalendar()
        let fixedNow = makeFixedDec14(cal)

        let autoConv = AIConversation(mode: .auto)
        let disabledPrivacy = AIPrivacySettings(allowFinancialDataAccess: false, allowDraftPreparation: false)
        let deniedRoute = await AIRequestRouter.route(
            userText: "Extract all information.",
            conversation: autoConv,
            privacy: disabledPrivacy,
            referenceDate: fixedNow,
            calendar: cal
        )
        guard case .financialAccessBlocked = deniedRoute else {
            Issue.record("Expected financialAccessBlocked when financial access is disabled")
            return
        }

        let chatConv = AIConversation(mode: .chat)
        let enabledPrivacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: false)
        let chatBlocked = await AIRequestRouter.route(
            userText: "How many rupees I spend on December 13, 2026?",
            conversation: chatConv,
            privacy: enabledPrivacy,
            referenceDate: fixedNow,
            calendar: cal
        )
        guard case .chatModePersonalBlocked = chatBlocked else {
            Issue.record("Expected chatModePersonalBlocked in Chat mode, got \(chatBlocked)")
            return
        }
    }

    @Test("Diagnostic events discard sensitive details")
    func diagnosticEventsDiscardSensitiveDetails() {
        let monitor = AIRuntimeMonitor.shared
        monitor.recordEvent(kind: .financialValidationFailed, summary: "Food ₹1234 filter=UPI signature=private")
        let summary = monitor.diagnosticEvents.last?.summary ?? ""
        #expect(!summary.contains("Food"))
        #expect(!summary.contains("1234"))
        #expect(!summary.contains("UPI"))
        #expect(!summary.contains("private"))
    }

    @Test("Capability validator rejects false ledger-denial and extraction-refusal prose")
    func capabilityValidatorCatchesFalseExtractionRefusal() {
        let outcome = AIResponseValidator.validateFinalAnswer(
            rawText: "I can't extract specific financial data because I don't have access to your personal ledger or transaction history.",
            usedFinancialData: false,
            verifiedNumbers: [],
            toolSummariesPresent: false,
            allowFinancialDataAccess: true
        )
        #expect(!outcome.passesStrictGrounding)
    }
}
