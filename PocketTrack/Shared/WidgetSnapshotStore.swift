//
//  WidgetSnapshotStore.swift
//  PocketTrack
//
//  App-Group atomic snapshot & privacy preference reader/writer shared by
//  `PocketTrack` and `PocketTrackWidgets`. Fails safely when App Group access is unavailable.
//

import Foundation

/// Outcome of loading the shared financial snapshot inside the main app or WidgetKit extension.
nonisolated enum WidgetSnapshotLoadResult: Sendable, Equatable {
    case loaded(WidgetFinancialSnapshot)
    case sharingDisabled
    case missingSnapshot
    case appGroupUnavailable
    case unsupportedVersion(found: Int)
    case corrupted
}

/// Manages versioned snapshot persistence in the shared App Group container using atomic writes.
nonisolated final class WidgetSnapshotStore: @unchecked Sendable {
    static let shared = WidgetSnapshotStore()

    private let appGroupIdentifier: String
    private let customDirectoryURL: URL?
    private let injectedUserDefaults: UserDefaults?
    private let fallbackUserDefaults: UserDefaults
    private let appGroupAvailabilityOverride: Bool?

    init(
        appGroupIdentifier: String = WidgetSharedConfiguration.appGroupIdentifier,
        customDirectoryURL: URL? = nil,
        userDefaults: UserDefaults? = nil,
        fallbackUserDefaults: UserDefaults = .standard,
        appGroupAvailabilityOverride: Bool? = nil
    ) {
        self.appGroupIdentifier = appGroupIdentifier
        self.customDirectoryURL = customDirectoryURL
        self.injectedUserDefaults = userDefaults
        self.fallbackUserDefaults = fallbackUserDefaults
        self.appGroupAvailabilityOverride = appGroupAvailabilityOverride
    }

    var isAppGroupAvailable: Bool {
        if let override = appGroupAvailabilityOverride {
            return override
        }
        guard !AppRuntimeIdentity.isAILab else { return false }
        return resolvedContainerDirectoryURL != nil
    }

    private var resolvedContainerDirectoryURL: URL? {
        if let customDirectoryURL {
            return customDirectoryURL
        }
        guard !AppRuntimeIdentity.isAILab else { return nil }
        guard let groupRoot = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier) else {
            return nil
        }
        return groupRoot.appendingPathComponent(WidgetSharedConfiguration.snapshotDirectoryName, isDirectory: true)
    }

    private var resolvedPreferencesDefaults: UserDefaults {
        if let injectedUserDefaults {
            return injectedUserDefaults
        }
        guard !AppRuntimeIdentity.isAILab else { return AppRuntimeIdentity.userDefaults }
        return UserDefaults(suiteName: appGroupIdentifier) ?? fallbackUserDefaults
    }

    private var snapshotFileURL: URL? {
        resolvedContainerDirectoryURL?.appendingPathComponent(WidgetSharedConfiguration.snapshotFilename, isDirectory: false)
    }

    // MARK: - Privacy Preferences

    func loadPrivacyPreferences() -> WidgetPrivacyPreferences {
        let defaults = resolvedPreferencesDefaults

        func boolValue(forKey key: String, default defaultValue: Bool) -> Bool {
            if defaults.object(forKey: key) != nil {
                return defaults.bool(forKey: key)
            }
            if defaults !== fallbackUserDefaults, fallbackUserDefaults.object(forKey: key) != nil {
                return fallbackUserDefaults.bool(forKey: key)
            }
            return defaultValue
        }

        return WidgetPrivacyPreferences(
            showAmountsOnHomeScreen: boolValue(
                forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.showAmountsOnHomeScreen,
                default: WidgetPrivacyPreferences.default.showAmountsOnHomeScreen
            ),
            showAmountsOnLockScreen: boolValue(
                forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.showAmountsOnLockScreen,
                default: WidgetPrivacyPreferences.default.showAmountsOnLockScreen
            ),
            isFinancialSharingEnabled: boolValue(
                forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.isFinancialSharingEnabled,
                default: WidgetPrivacyPreferences.default.isFinancialSharingEnabled
            )
        )
    }

    func savePrivacyPreferences(_ preferences: WidgetPrivacyPreferences) {
        let defaultsList: [UserDefaults] = resolvedPreferencesDefaults === fallbackUserDefaults
            ? [fallbackUserDefaults]
            : [resolvedPreferencesDefaults, fallbackUserDefaults]

        for defaults in defaultsList {
            defaults.set(preferences.showAmountsOnHomeScreen, forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.showAmountsOnHomeScreen)
            defaults.set(preferences.showAmountsOnLockScreen, forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.showAmountsOnLockScreen)
            defaults.set(preferences.isFinancialSharingEnabled, forKey: WidgetSharedConfiguration.PrivacyDefaultsKey.isFinancialSharingEnabled)
        }
    }

    // MARK: - Snapshot Read / Write / Delete

    @discardableResult
    func writeSnapshot(_ snapshot: WidgetFinancialSnapshot) -> Bool {
        guard isAppGroupAvailable, let dirURL = resolvedContainerDirectoryURL, let fileURL = snapshotFileURL else {
            return false
        }

        do {
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            let data = try encoder.encode(snapshot)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch {
            return false
        }
    }

    func loadSnapshot() -> WidgetSnapshotLoadResult {
        let preferences = loadPrivacyPreferences()
        if !preferences.isFinancialSharingEnabled {
            return .sharingDisabled
        }

        guard isAppGroupAvailable, let fileURL = snapshotFileURL else {
            return .appGroupUnavailable
        }

        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return .missingSnapshot
        }

        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            return .corrupted
        }

        // Probe version safely before strict decoding
        struct VersionProbe: Decodable {
            let version: Int
        }
        if let probe = try? JSONDecoder().decode(VersionProbe.self, from: data),
           probe.version != WidgetSharedConfiguration.currentSnapshotVersion {
            return .unsupportedVersion(found: probe.version)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(WidgetFinancialSnapshot.self, from: data),
              snapshot.version == WidgetSharedConfiguration.currentSnapshotVersion,
              snapshot.dailyExpenses.value >= .zero,
              snapshot.dailyIncome.value >= .zero,
              snapshot.monthlyIncome.value >= .zero,
              snapshot.monthlyExpenses.value >= .zero,
              snapshot.dailyExpenseTransactionCount >= 0,
              snapshot.monthlyTransactionCount >= 0 else {
            return .corrupted
        }

        if !snapshot.privacy.isFinancialSharingEnabled {
            return .sharingDisabled
        }

        return .loaded(snapshot)
    }

    func clearSnapshot() {
        guard let fileURL = snapshotFileURL else { return }
        if FileManager.default.fileExists(atPath: fileURL.path) {
            try? FileManager.default.removeItem(at: fileURL)
        }
    }
}
