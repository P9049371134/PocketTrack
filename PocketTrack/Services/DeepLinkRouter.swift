//
//  DeepLinkRouter.swift
//  PocketTrack
//
//  Centralized router for `pockettrack://` widget/shortcut deep links and App Intents.
//  Validates all routes & parameters, prevents duplicate triggers and conflicting modals,
//  preserves unsaved user drafts, and never auto-saves transactions.
//

import Foundation
import Observation
import SwiftData

/// Validates `pockettrack://smartadd` deep links safely without auto-saving or logging raw descriptions.
@MainActor
enum SmartAddURLParser {
    static let smartAddHost = "smartadd"

    enum ParseOutcome: Equatable {
        case matched(SmartAddLaunchRequest)
        case malformed(String)
        case notSmartAddURL
    }

    static func parse(_ url: URL) -> ParseOutcome {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme?.lowercased(),
              urlScheme == QuickAddURLParser.scheme else {
            return .notSmartAddURL
        }

        let host = components.host?.lowercased() ?? ""
        let normalizedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        guard host == smartAddHost || (host.isEmpty && normalizedPath == smartAddHost) else {
            return .notSmartAddURL
        }

        var rawTextParam: String?
        for item in components.queryItems ?? [] {
            let key = item.name.lowercased()
            if key == "text" || key == "description" || key == "q" {
                rawTextParam = item.value
                break
            }
        }

        guard let rawText = rawTextParam else {
            return .matched(SmartAddLaunchRequest(initialText: ""))
        }

        let strippedScalars = rawText.unicodeScalars.filter { scalar in
            !CharacterSet.controlCharacters.contains(scalar) || scalar == " " || scalar == "\n"
        }
        let cleaned = String(String.UnicodeScalarView(strippedScalars)).trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty {
            return .malformed("Smart Add shortcut text was empty.")
        }

        if cleaned.count > NaturalLanguageDraftParser.maxInputLength {
            let bounded = String(cleaned.prefix(NaturalLanguageDraftParser.maxInputLength))
            return .matched(
                SmartAddLaunchRequest(
                    initialText: bounded,
                    warningMessage: "Shortcut text exceeded \(NaturalLanguageDraftParser.maxInputLength) characters and was trimmed."
                )
            )
        }

        return .matched(SmartAddLaunchRequest(initialText: cleaned))
    }
}

/// Validated non-auto-saving routes parsed from `pockettrack://` URLs.
enum PocketTrackURLRoute: Equatable {
    case quickAdd(QuickAddDraft)
    case smartAdd(SmartAddLaunchRequest)
    case scanReceipt
    case aiAssistant
    case reports
    case budgets
    case transactions(period: TransactionPeriodFilterPreset)
}

nonisolated enum TransactionPeriodFilterPreset: String, CaseIterable, Identifiable, Sendable, Equatable {
    case all
    case today
    case month

    var id: String { rawValue }
}

/// Outcome of validating an incoming `pockettrack://` URL.
enum URLRouteParseOutcome: Equatable {
    case matched(PocketTrackURLRoute)
    case unsupported(String)
    case ignoredNonPocketTrackScheme
}

/// Central navigation & modal router shared by `PocketTrackApp`, `MainTabView`, and App Intents.
@Observable
@MainActor
final class DeepLinkRouter {
    static let shared = DeepLinkRouter()

    // MARK: - Presentation & Navigation State

    var requestedTab: MainTabView.Tab = .home
    var activeQuickAddDraft: QuickAddDraft?
    var activeSmartAddRequest: SmartAddLaunchRequest?
    var isPresentingReceiptScanner = false
    var isPresentingAIAssistant = false
    var shouldOpenBudgetsFromReports = false
    var transactionPeriodFilterRequested: TransactionPeriodFilterPreset?
    var unsupportedURLMessage: String?

    /// Guards unsaved user edits inside open forms before switching to a widget route.
    var hasUnsavedEntryDraft = false
    var pendingDeferredRoute: PocketTrackURLRoute?
    var pendingPostUnlockRoute: PocketTrackURLRoute?

    private var lastHandledURLString: String?
    private var lastHandledDate: Date = .distantPast

    private init() {}

    // MARK: - Route Parsing

    static func parseRoute(from url: URL, in context: ModelContext) -> URLRouteParseOutcome {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let urlScheme = components.scheme?.lowercased(),
              urlScheme == QuickAddURLParser.scheme else {
            return .ignoredNonPocketTrackScheme
        }

        let host = components.host?.lowercased() ?? ""
        let normalizedPath = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
        let routeKey = host.isEmpty ? normalizedPath : host

        // Require simple known routes without nested unexpected path traversal
        if !host.isEmpty && !normalizedPath.isEmpty {
            return .unsupported("That PocketTrack link is not supported.")
        }

        switch routeKey {
        case SmartAddURLParser.smartAddHost:
            switch SmartAddURLParser.parse(url) {
            case .matched(let req):
                return .matched(.smartAdd(req))
            case .malformed(let msg):
                return .unsupported(msg)
            case .notSmartAddURL:
                return .unsupported("Invalid Smart Add shortcut link.")
            }

        case QuickAddURLParser.quickAddHost:
            if let draft = QuickAddURLParser.parse(url, in: context) {
                return .matched(.quickAdd(draft))
            }
            return .unsupported("Invalid Quick Add shortcut link.")

        case "scanreceipt":
            return .matched(.scanReceipt)

        case "ai", "assistant":
            return .matched(.aiAssistant)

        case "reports":
            return .matched(.reports)

        case "budgets":
            return .matched(.budgets)

        case "transactions":
            let queryItems = components.queryItems ?? []
            var preset: TransactionPeriodFilterPreset = .all
            for item in queryItems {
                let name = item.name.lowercased()
                let value = (item.value ?? "").lowercased()
                if name == "period" {
                    if value == "today" {
                        preset = .today
                    } else if value == "month" {
                        preset = .month
                    } else if value == "all" {
                        preset = .all
                    } else {
                        return .unsupported("Unsupported transactions period filter \"\(value)\".")
                    }
                } else {
                    return .unsupported("Unsupported transactions link parameter \"\(name)\".")
                }
            }
            return .matched(.transactions(period: preset))

        default:
            return .unsupported("That PocketTrack shortcut link is not supported. Use quickadd, smartadd, scanreceipt, reports, budgets, or transactions.")
        }
    }

    // MARK: - Routing Execution

    func handleIncomingURL(
        _ url: URL,
        in context: ModelContext,
        now: Date = .now,
        isAppLocked: Bool? = nil
    ) {
        // Deduplicate rapid repeated delivery of the exact same URL within 0.6s
        let urlKey = url.absoluteString
        if lastHandledURLString == urlKey && now.timeIntervalSince(lastHandledDate) < 0.6 {
            return
        }

        switch Self.parseRoute(from: url, in: context) {
        case .ignoredNonPocketTrackScheme:
            return
        case .unsupported(let message):
            let currentlyLocked = isAppLocked ?? (AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked)
            if !currentlyLocked {
                unsupportedURLMessage = message
            }
            return
        case .matched(let route):
            lastHandledURLString = urlKey
            lastHandledDate = now
            routeOrDeferIfUnsaved(route, isAppLocked: isAppLocked)
        }
    }

    func routeOrDeferIfUnsaved(_ route: PocketTrackURLRoute, isAppLocked: Bool? = nil) {
        unsupportedURLMessage = nil
        let currentlyLocked = isAppLocked ?? (AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked)

        if currentlyLocked {
            pendingPostUnlockRoute = route
            return
        }

        if hasUnsavedEntryDraft {
            pendingDeferredRoute = route
            return
        }

        applyRoute(route)
    }

    func consumePendingPostUnlockRouteIfUnlocked(isAppLocked: Bool? = nil) {
        let currentlyLocked = isAppLocked ?? (AppLockController.shared.isAppLockEnabled && AppLockController.shared.isLocked)
        guard !currentlyLocked, let route = pendingPostUnlockRoute else { return }
        pendingPostUnlockRoute = nil
        routeOrDeferIfUnsaved(route, isAppLocked: false)
    }

    func confirmPendingDeferredRoute() {
        guard let route = pendingDeferredRoute else { return }
        pendingDeferredRoute = nil
        hasUnsavedEntryDraft = false
        applyRoute(route)
    }

    func cancelPendingDeferredRoute() {
        pendingDeferredRoute = nil
    }

    private func applyRoute(_ route: PocketTrackURLRoute) {
        // Dismiss potentially conflicting router-managed sheets cleanly before presenting
        activeQuickAddDraft = nil
        activeSmartAddRequest = nil
        isPresentingReceiptScanner = false
        isPresentingAIAssistant = false
        shouldOpenBudgetsFromReports = false

        switch route {
        case .quickAdd(let draft):
            activeQuickAddDraft = draft
        case .smartAdd(let request):
            activeSmartAddRequest = request
        case .scanReceipt:
            isPresentingReceiptScanner = true
        case .aiAssistant:
            isPresentingAIAssistant = true
        case .reports:
            requestedTab = .reports
        case .budgets:
            requestedTab = .reports
            shouldOpenBudgetsFromReports = true
        case .transactions(let period):
            requestedTab = .transactions
            transactionPeriodFilterRequested = period
        }
    }

    func presentQuickAdd(_ draft: QuickAddDraft) {
        routeOrDeferIfUnsaved(.quickAdd(draft))
    }

    func presentSmartAdd(_ request: SmartAddLaunchRequest) {
        routeOrDeferIfUnsaved(.smartAdd(request))
    }

    func presentScanReceipt() {
        routeOrDeferIfUnsaved(.scanReceipt)
    }

    func resetDeduplicationForTesting() {
        lastHandledURLString = nil
        lastHandledDate = .distantPast
        hasUnsavedEntryDraft = false
        pendingDeferredRoute = nil
        pendingPostUnlockRoute = nil
        unsupportedURLMessage = nil
    }
}
