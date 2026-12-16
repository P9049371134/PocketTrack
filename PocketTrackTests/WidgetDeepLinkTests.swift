//
//  WidgetDeepLinkTests.swift
//  PocketTrackTests
//
//  Tests all widget & shortcut `pockettrack://` routes, invalid URL rejection,
//  unsaved draft preservation, duplicate delivery deduplication, and zero auto-save.
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct WidgetDeepLinkTests {
    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        return try ModelContainer(for: PersistenceController.schema, configurations: [config])
    }

    @Test func parsesWidgetRoutesAndRejectsInvalidURLsWithoutSaving() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let initialTxCount = try context.fetchCount(FetchDescriptor<Transaction>())

        // 1. Quick Add route
        let quickAddURL = try #require(URL(string: "pockettrack://quickadd"))
        if case .matched(.quickAdd) = DeepLinkRouter.parseRoute(from: quickAddURL, in: context) {
            // Pass
        } else {
            Issue.record("Expected quickAdd route")
        }

        // 2. Smart Add route
        let smartAddURL = try #require(URL(string: "pockettrack://smartadd?text=Paid%20200%20UPI"))
        if case .matched(.smartAdd(let req)) = DeepLinkRouter.parseRoute(from: smartAddURL, in: context) {
            #expect(req.initialText == "Paid 200 UPI")
        } else {
            Issue.record("Expected smartAdd route")
        }

        // 3. Scan Receipt route
        let scanURL = try #require(URL(string: "pockettrack://scanreceipt"))
        #expect(DeepLinkRouter.parseRoute(from: scanURL, in: context) == .matched(.scanReceipt))

        // 4. Reports route
        let reportsURL = try #require(URL(string: "pockettrack://reports"))
        #expect(DeepLinkRouter.parseRoute(from: reportsURL, in: context) == .matched(.reports))

        // 5. Budgets route
        let budgetsURL = try #require(URL(string: "pockettrack://budgets"))
        #expect(DeepLinkRouter.parseRoute(from: budgetsURL, in: context) == .matched(.budgets))

        // 6. Transactions Today & Monthly routes
        let txTodayURL = try #require(URL(string: "pockettrack://transactions?period=today"))
        #expect(DeepLinkRouter.parseRoute(from: txTodayURL, in: context) == .matched(.transactions(period: .today)))

        let txMonthURL = try #require(URL(string: "pockettrack://transactions?period=month"))
        #expect(DeepLinkRouter.parseRoute(from: txMonthURL, in: context) == .matched(.transactions(period: .month)))

        // 7. Reject malformed / unknown routes & parameters
        let badPeriod = try #require(URL(string: "pockettrack://transactions?period=yearly"))
        if case .unsupported = DeepLinkRouter.parseRoute(from: badPeriod, in: context) {
            // Pass
        } else {
            Issue.record("Expected unsupported outcome for period=yearly")
        }

        let unknownRoute = try #require(URL(string: "pockettrack://deleteall"))
        if case .unsupported = DeepLinkRouter.parseRoute(from: unknownRoute, in: context) {
            // Pass
        } else {
            Issue.record("Expected unsupported outcome for unknown host")
        }

        // Zero transactions created by any URL routing
        let afterTxCount = try context.fetchCount(FetchDescriptor<Transaction>())
        #expect(afterTxCount == initialTxCount)
    }

    @Test func routerPreservesUnsavedDraftsAndDeduplicatesRepeatedURLs() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let router = DeepLinkRouter.shared
        router.resetDeduplicationForTesting()
        defer { router.resetDeduplicationForTesting() }

        let reportsURL = try #require(URL(string: "pockettrack://reports"))
        let scanURL = try #require(URL(string: "pockettrack://scanreceipt"))

        // Clean launch -> switches to Reports tab
        let t0 = Date(timeIntervalSince1970: 1_000_000)
        router.handleIncomingURL(reportsURL, in: context, now: t0)
        #expect(router.requestedTab == .reports)

        // Rapid duplicate delivery within 0.6s does not discard user changes
        router.requestedTab = .home
        router.handleIncomingURL(reportsURL, in: context, now: t0.addingTimeInterval(0.2))
        #expect(router.requestedTab == .home)

        // Unsaved draft protection defers incoming widget link instead of wiping modal
        router.hasUnsavedEntryDraft = true
        router.handleIncomingURL(scanURL, in: context, now: t0.addingTimeInterval(2.0))
        #expect(router.pendingDeferredRoute == .scanReceipt)
        #expect(router.isPresentingReceiptScanner == false)

        router.confirmPendingDeferredRoute()
        #expect(router.pendingDeferredRoute == nil)
        #expect(router.isPresentingReceiptScanner == true)
        router.isPresentingReceiptScanner = false
    }
}
