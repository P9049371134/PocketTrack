//
//  AppAppearanceSettings.swift
//  PocketTrack
//
//  Centralized, persistent appearance, atmospheric backdrop style, ambient motion,
//  and tactile haptic preferences for Emerald Intelligence.
//

import Foundation
import Observation

/// Controls the speed and amplitude of animated atmospheric and orbital motion.
nonisolated enum AmbientMotionIntensity: String, CaseIterable, Identifiable, Sendable {
    case subtle
    case balanced
    case expressive

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .subtle: return "Subtle"
        case .balanced: return "Balanced"
        case .expressive: return "Expressive"
        }
    }

    var speedMultiplier: Double {
        switch self {
        case .subtle: return 0.68
        case .balanced: return 1.12
        case .expressive: return 1.52
        }
    }

    var amplitudeMultiplier: Double {
        switch self {
        case .subtle: return 0.72
        case .balanced: return 1.0
        case .expressive: return 1.28
        }
    }
}

/// Persistent app-wide preferences for Emerald Intelligence atmospheric styling, motion, and haptics.
@Observable
@MainActor
final class AppAppearanceSettings {
    static let shared = AppAppearanceSettings()

    enum StorageKey {
        static let backdropStyle = "pockettrack_backdrop_style"
        static let ambientAnimationEnabled = "pockettrack_ambient_animation_enabled"
        static let motionIntensity = "pockettrack_ambient_motion_intensity"
        static let orbAnimationEnabled = "pockettrack_orb_animation_enabled"
        static let hapticsEnabled = "pockettrack_haptics_enabled"
    }

    var backdropStyle: EmeraldSilkVariation {
        didSet {
            userDefaults.set(backdropStyle.persistenceKey, forKey: StorageKey.backdropStyle)
        }
    }

    var ambientAnimationEnabled: Bool {
        didSet {
            userDefaults.set(ambientAnimationEnabled, forKey: StorageKey.ambientAnimationEnabled)
        }
    }

    var motionIntensity: AmbientMotionIntensity {
        didSet {
            userDefaults.set(motionIntensity.rawValue, forKey: StorageKey.motionIntensity)
        }
    }

    var orbAnimationEnabled: Bool {
        didSet {
            userDefaults.set(orbAnimationEnabled, forKey: StorageKey.orbAnimationEnabled)
        }
    }

    var hapticsEnabled: Bool {
        didSet {
            userDefaults.set(hapticsEnabled, forKey: StorageKey.hapticsEnabled)
        }
    }

    @ObservationIgnored private let userDefaults: UserDefaults

    init(userDefaults: UserDefaults = AppRuntimeIdentity.userDefaults) {
        self.userDefaults = userDefaults

        let savedStyleRaw = userDefaults.string(forKey: StorageKey.backdropStyle)
        self.backdropStyle = EmeraldSilkVariation.from(persistenceKey: savedStyleRaw)

        if let storedAmbient = userDefaults.object(forKey: StorageKey.ambientAnimationEnabled) as? Bool {
            self.ambientAnimationEnabled = storedAmbient
        } else {
            self.ambientAnimationEnabled = true
        }

        if let rawIntensity = userDefaults.string(forKey: StorageKey.motionIntensity),
           let parsedIntensity = AmbientMotionIntensity(rawValue: rawIntensity) {
            self.motionIntensity = parsedIntensity
        } else {
            self.motionIntensity = .balanced
        }

        if let storedOrb = userDefaults.object(forKey: StorageKey.orbAnimationEnabled) as? Bool {
            self.orbAnimationEnabled = storedOrb
        } else {
            self.orbAnimationEnabled = true
        }

        if let storedHaptics = userDefaults.object(forKey: StorageKey.hapticsEnabled) as? Bool {
            self.hapticsEnabled = storedHaptics
        } else {
            self.hapticsEnabled = true
        }
    }

    /// Restores customization settings to balanced Emerald Intelligence defaults while preserving Light/Dark/System theme.
    func restoreDefaults() {
        backdropStyle = .emeraldSilk
        ambientAnimationEnabled = true
        motionIntensity = .balanced
        orbAnimationEnabled = true
        hapticsEnabled = true
    }
}
