//
//  AppRuntimeIdentity.swift
//  PocketTrack
//
//  Isolates bundle identity, storage paths, UserDefaults suites, URL schemes,
//  and widget App Group access between `PocketTrack` and `PocketTrack AI Lab`.
//

import Foundation

nonisolated enum AppRuntimeIdentity {
    static let productionBundleID = "com.example.PocketTrack"
    static let aiLabBundleID = "com.example.PocketTrack.ailab"
    static let widgetBundleID = "com.example.PocketTrack.widgets"

    static var isAILab: Bool {
        #if AILAB_BUILD
        return true
        #else
        return Bundle.main.bundleIdentifier == aiLabBundleID
        #endif
    }

    static var appDisplayName: String {
        isAILab ? "PocketTrack AI Lab" : "PocketTrack"
    }

    static var urlScheme: String {
        isAILab ? "pockettracklab" : "pockettrack"
    }

    static var userDefaults: UserDefaults {
        if isAILab, let suite = UserDefaults(suiteName: aiLabBundleID) {
            return suite
        }
        return .standard
    }

    static func applicationSupportBaseURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        if isAILab {
            let dir = appSupport.appendingPathComponent("PocketTrackAILab", isDirectory: true)
            if !fileManager.fileExists(atPath: dir.path) {
                try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            return dir
        }
        return appSupport
    }

    static func swiftDataStoreURL(fileManager: FileManager = .default) -> URL? {
        guard isAILab else { return nil }
        return applicationSupportBaseURL(fileManager: fileManager).appendingPathComponent("ailab.store")
    }
}
