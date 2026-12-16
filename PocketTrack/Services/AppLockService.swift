//
//  AppLockService.swift
//  PocketTrack
//
//  Optional Face ID / Touch ID / Device Passcode screen protection for PocketTrack.
//  Disabled by default; protects app UI access and blocks background Shortcut logging
//  when enabled, while preserving non-destructive local storage.
//

import Foundation
import LocalAuthentication
import Observation
import SwiftUI

nonisolated enum AppLockDelay: Int, CaseIterable, Identifiable, Sendable {
    case immediately = 0
    case thirtySeconds = 30
    case oneMinute = 60
    case fiveMinutes = 300

    var id: Int { rawValue }

    var displayName: String {
        switch self {
        case .immediately: return "Immediately"
        case .thirtySeconds: return "After 30 seconds"
        case .oneMinute: return "After 1 minute"
        case .fiveMinutes: return "After 5 minutes"
        }
    }
}

nonisolated enum AppLockAvailability: Equatable, Sendable {
    case faceID
    case touchID
    case opticID
    case passcodeOnly
    case unavailable(String)

    var displayName: String {
        switch self {
        case .faceID: return "Face ID & Passcode"
        case .touchID: return "Touch ID & Passcode"
        case .opticID: return "Optic ID & Passcode"
        case .passcodeOnly: return "Device Passcode"
        case .unavailable: return "Unavailable"
        }
    }

    var unlockActionTitle: String {
        switch self {
        case .faceID: return "Unlock with Face ID"
        case .touchID: return "Unlock with Touch ID"
        case .opticID: return "Unlock with Optic ID"
        case .passcodeOnly, .unavailable: return "Unlock with Passcode"
        }
    }

    var systemImageName: String {
        switch self {
        case .faceID: return "faceid"
        case .touchID: return "touchid"
        case .opticID: return "opticid"
        case .passcodeOnly: return "lock.fill"
        case .unavailable: return "exclamationmark.lock.fill"
        }
    }

    var canProtectApp: Bool {
        if case .unavailable = self {
            return false
        }
        return true
    }
}

nonisolated enum BiometricAuthOutcome: Equatable, Sendable {
    case succeeded
    case cancelled
    case failed(String)
    case unavailable(String)
}

@MainActor
protocol BiometricAuthenticating: AnyObject {
    func availability() -> AppLockAvailability
    func authenticate(reason: String) async -> BiometricAuthOutcome
}

@MainActor
final class LocalAuthenticationProvider: BiometricAuthenticating {
    nonisolated init() {}

    func availability() -> AppLockAvailability {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
            let reason = error?.localizedDescription ?? "Enable a device passcode or Face ID in iOS Settings."
            return .unavailable(reason)
        }

        switch context.biometryType {
        case .faceID:
            return .faceID
        case .touchID:
            return .touchID
        case .opticID:
            return .opticID
        case .none:
            return .passcodeOnly
        @unknown default:
            return .passcodeOnly
        }
    }

    func authenticate(reason: String) async -> BiometricAuthOutcome {
        let context = LAContext()
        context.localizedFallbackTitle = "Use Device Passcode"
        var canEvaluateError: NSError?

        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &canEvaluateError) else {
            let message = canEvaluateError?.localizedDescription
                ?? "Set up a device passcode in iOS Settings to use PocketTrack App Lock."
            return .unavailable(message)
        }

        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason) { success, authError in
                if success {
                    continuation.resume(returning: .succeeded)
                    return
                }

                if let laError = authError as? LAError {
                    switch laError.code {
                    case .userCancel, .systemCancel, .appCancel:
                        continuation.resume(returning: .cancelled)
                    case .passcodeNotSet:
                        continuation.resume(returning: .unavailable("Set a device passcode in iOS Settings to unlock PocketTrack."))
                    case .biometryNotAvailable, .biometryNotEnrolled:
                        continuation.resume(returning: .unavailable(laError.localizedDescription))
                    case .authenticationFailed, .biometryLockout:
                        continuation.resume(returning: .failed("Authentication failed. Tap Unlock to try again with Face ID or Device Passcode."))
                    default:
                        continuation.resume(returning: .failed(laError.localizedDescription))
                    }
                    return
                }

                continuation.resume(
                    returning: .failed(authError?.localizedDescription ?? "Authentication failed. Please try again.")
                )
            }
        }
    }
}

nonisolated protocol AppLockPreferencesStoring {
    func bool(forKey defaultName: String) -> Bool
    func integer(forKey defaultName: String) -> Int
    func object(forKey defaultName: String) -> Any?
    func set(_ value: Bool, forKey defaultName: String)
    func set(_ value: Int, forKey defaultName: String)
}

extension UserDefaults: AppLockPreferencesStoring {}

@Observable
@MainActor
final class AppLockController {
    nonisolated enum PreferencesKey {
        static let appLockEnabled = "pockettrack.security.appLockEnabled"
        static let lockDelaySeconds = "pockettrack.security.appLockDelaySeconds"
        static let hideInAppSwitcher = "pockettrack.security.hideInAppSwitcher"
    }

    static let shared = AppLockController()

    private let store: any AppLockPreferencesStoring
    private let authenticator: any BiometricAuthenticating

    private(set) var isAppLockEnabled: Bool
    private(set) var lockDelay: AppLockDelay
    private(set) var hideFinancialInfoInAppSwitcher: Bool
    private(set) var isLocked: Bool
    private(set) var isAuthenticating = false
    private(set) var lastAuthErrorMessage: String?
    private(set) var availability: AppLockAvailability
    private(set) var backgroundedAt: Date?
    private var lastSuccessfulUnlockAt: Date?

    init(
        store: any AppLockPreferencesStoring = AppRuntimeIdentity.userDefaults,
        authenticator: any BiometricAuthenticating = LocalAuthenticationProvider()
    ) {
        self.store = store
        self.authenticator = authenticator

        let enabled = store.bool(forKey: PreferencesKey.appLockEnabled)
        let savedDelay = store.integer(forKey: PreferencesKey.lockDelaySeconds)
        let resolvedDelay = AppLockDelay(rawValue: savedDelay) ?? .immediately
        let hideSwitcher: Bool
        if store.object(forKey: PreferencesKey.hideInAppSwitcher) == nil {
            hideSwitcher = true
        } else {
            hideSwitcher = store.bool(forKey: PreferencesKey.hideInAppSwitcher)
        }

        self.isAppLockEnabled = enabled
        self.lockDelay = resolvedDelay
        self.hideFinancialInfoInAppSwitcher = hideSwitcher
        self.isLocked = enabled
        self.availability = authenticator.availability()
    }

    func refreshAvailability() {
        availability = authenticator.availability()
    }

    func handleScenePhaseChange(_ phase: ScenePhase, now: Date = .now) {
        switch phase {
        case .background:
            if isAppLockEnabled, backgroundedAt == nil {
                backgroundedAt = now
            }

        case .inactive:
            // Do not set backgroundedAt or re-lock during transient system sheets (like Face ID prompt).
            break

        case .active:
            refreshAvailability()
            guard isAppLockEnabled else {
                backgroundedAt = nil
                isLocked = false
                return
            }

            if let backgroundedAt {
                let elapsed = now.timeIntervalSince(backgroundedAt)
                self.backgroundedAt = nil
                if elapsed >= TimeInterval(lockDelay.rawValue) {
                    isLocked = true
                    lastSuccessfulUnlockAt = nil
                    lastAuthErrorMessage = nil
                    notifyLockRevocation()
                }
            }

        @unknown default:
            break
        }
    }

    @discardableResult
    func unlockIfNeeded(now: Date = .now) async -> Bool {
        guard isAppLockEnabled else {
            isLocked = false
            lastAuthErrorMessage = nil
            return true
        }
        guard isLocked else { return true }
        guard !isAuthenticating else { return false }

        // Prevent immediate re-prompt bounce within 0.4s of an unlock event (never bypassing on negative clock skew)
        if let lastUnlock = lastSuccessfulUnlockAt {
            let delta = now.timeIntervalSince(lastUnlock)
            if delta >= 0 && delta < 0.4 {
                isLocked = false
                return true
            }
        }

        isAuthenticating = true
        defer { isAuthenticating = false }

        refreshAvailability()
        let outcome = await authenticator.authenticate(
            reason: "Unlock PocketTrack to access your financial records."
        )

        switch outcome {
        case .succeeded:
            isLocked = false
            lastAuthErrorMessage = nil
            lastSuccessfulUnlockAt = now
            backgroundedAt = nil
            return true

        case .cancelled:
            lastAuthErrorMessage = "Authentication was canceled. Tap Unlock to try again."
            return false

        case .failed(let message):
            lastAuthErrorMessage = message
            return false

        case .unavailable(let message):
            lastAuthErrorMessage = message
            return false
        }
    }

    @discardableResult
    func setAppLockEnabled(_ enabled: Bool, now: Date = .now) async -> Bool {
        if enabled == isAppLockEnabled {
            return true
        }
        guard !isAuthenticating else { return false }

        isAuthenticating = true
        defer { isAuthenticating = false }

        refreshAvailability()
        if enabled {
            guard availability.canProtectApp else {
                lastAuthErrorMessage = "Set up Face ID, Touch ID, or a Device Passcode in iOS Settings before enabling App Lock."
                return false
            }
            let outcome = await authenticator.authenticate(
                reason: "Authenticate to enable App Lock for PocketTrack."
            )
            switch outcome {
            case .succeeded:
                isAppLockEnabled = true
                isLocked = false
                backgroundedAt = nil
                lastSuccessfulUnlockAt = now
                lastAuthErrorMessage = nil
                store.set(true, forKey: PreferencesKey.appLockEnabled)
                return true
            case .cancelled:
                lastAuthErrorMessage = "App Lock was not enabled because authentication was canceled."
                return false
            case .failed(let message), .unavailable(let message):
                lastAuthErrorMessage = message
                return false
            }
        } else {
            let outcome = await authenticator.authenticate(
                reason: "Authenticate to turn off App Lock in PocketTrack."
            )
            switch outcome {
            case .succeeded:
                isAppLockEnabled = false
                isLocked = false
                backgroundedAt = nil
                lastAuthErrorMessage = nil
                store.set(false, forKey: PreferencesKey.appLockEnabled)
                return true
            case .cancelled:
                lastAuthErrorMessage = "Authentication is required to disable App Lock."
                return false
            case .failed(let message), .unavailable(let message):
                lastAuthErrorMessage = message
                return false
            }
        }
    }

    func setLockDelay(_ delay: AppLockDelay) {
        lockDelay = delay
        store.set(delay.rawValue, forKey: PreferencesKey.lockDelaySeconds)
    }

    func setHideInAppSwitcher(_ hide: Bool) {
        hideFinancialInfoInAppSwitcher = hide
        store.set(hide, forKey: PreferencesKey.hideInAppSwitcher)
    }

    func lockNow() {
        guard isAppLockEnabled else { return }
        isLocked = true
        backgroundedAt = nil
        lastSuccessfulUnlockAt = nil
        lastAuthErrorMessage = nil
        notifyLockRevocation()
    }

    private func notifyLockRevocation() {
        AIChatStorageService.shared.bumpAuthorizationRevision()
        Task { @MainActor in
            await LocalModelManager.shared.handlePrivacyOrLockRevocation()
        }
    }

    func clearErrorMessage() {
        lastAuthErrorMessage = nil
    }
}
