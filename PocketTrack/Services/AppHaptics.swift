//
//  AppHaptics.swift
//  PocketTrack
//
//  Unified, preference-respecting tactile haptic engine using prepared UIKit
//  feedback generators with anti-duplication guards.
//

import Foundation
#if canImport(UIKit)
import UIKit
#endif

enum AppHapticEvent: Equatable, Sendable {
    case orbTouchPrepared
    case orbLongPressActivated
    case radialSelectionChanged(EmeraldOrbAction)
    case orbActionCommitted
    case operationSucceeded
    case operationFailed
    case subtleSelection
}

/// Centralized main-actor tactile feedback coordinator that respects user haptic preferences
/// and prevents duplicate or per-frame haptic bursts.
@MainActor
final class AppHaptics {
    static let shared = AppHaptics()

    private let settingsProvider: () -> AppAppearanceSettings
    private let nowProvider: () -> TimeInterval
    private var eventSink: ((AppHapticEvent) -> Void)?

    #if canImport(UIKit)
    private lazy var lightImpact = UIImpactFeedbackGenerator(style: .light)
    private lazy var mediumImpact = UIImpactFeedbackGenerator(style: .medium)
    private lazy var selectionGenerator = UISelectionFeedbackGenerator()
    private lazy var notificationGenerator = UINotificationFeedbackGenerator()
    #endif

    private var lastRadialAction: EmeraldOrbAction?
    private var lastRadialHapticAt: TimeInterval = -.infinity
    private var lastNotificationAt: TimeInterval = -.infinity
    private var lastCommitAt: TimeInterval = -.infinity

    init(
        settingsProvider: (@MainActor () -> AppAppearanceSettings)? = nil,
        nowProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        eventSink: ((AppHapticEvent) -> Void)? = nil
    ) {
        self.settingsProvider = settingsProvider ?? { AppAppearanceSettings.shared }
        self.nowProvider = nowProvider
        self.eventSink = eventSink
    }

    var isEnabled: Bool {
        settingsProvider().hapticsEnabled
    }

    func prepareOrbTouchDown() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        lightImpact.prepare()
        selectionGenerator.prepare()
        mediumImpact.prepare()
        #endif
        eventSink?(.orbTouchPrepared)
    }

    func orbLongPressActivated() {
        guard isEnabled else { return }
        lastRadialAction = nil
        #if canImport(UIKit)
        lightImpact.impactOccurred(intensity: 0.78)
        selectionGenerator.prepare()
        #endif
        eventSink?(.orbLongPressActivated)
    }

    func radialSelectionChanged(to action: EmeraldOrbAction?) {
        guard let action else {
            lastRadialAction = nil
            return
        }
        guard lastRadialAction != action else { return }
        let now = nowProvider()
        guard now - lastRadialHapticAt >= 0.03 else {
            lastRadialAction = action
            return
        }
        lastRadialAction = action
        lastRadialHapticAt = now

        guard isEnabled else { return }
        #if canImport(UIKit)
        selectionGenerator.selectionChanged()
        selectionGenerator.prepare()
        #endif
        eventSink?(.radialSelectionChanged(action))
    }

    func resetRadialSelectionTracking() {
        lastRadialAction = nil
    }

    func orbActionCommitted() {
        lastRadialAction = nil
        let now = nowProvider()
        guard now - lastCommitAt >= 0.12 else { return }
        lastCommitAt = now

        guard isEnabled else { return }
        #if canImport(UIKit)
        mediumImpact.impactOccurred(intensity: 0.68)
        #endif
        eventSink?(.orbActionCommitted)
    }

    func subtleSelection() {
        guard isEnabled else { return }
        #if canImport(UIKit)
        selectionGenerator.selectionChanged()
        #endif
        eventSink?(.subtleSelection)
    }

    func operationSucceeded() {
        let now = nowProvider()
        guard now - lastNotificationAt >= 0.25 else { return }
        lastNotificationAt = now

        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.success)
        #endif
        eventSink?(.operationSucceeded)
    }

    func operationFailed() {
        let now = nowProvider()
        guard now - lastNotificationAt >= 0.25 else { return }
        lastNotificationAt = now

        guard isEnabled else { return }
        #if canImport(UIKit)
        notificationGenerator.notificationOccurred(.error)
        #endif
        eventSink?(.operationFailed)
    }
}
