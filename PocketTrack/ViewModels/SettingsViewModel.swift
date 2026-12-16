//
//  SettingsViewModel.swift
//  PocketTrack
//

import Foundation
import Observation

@Observable
final class SettingsViewModel {
    var appVersion: String {
        let shortVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(shortVersion) (\(buildNumber))"
    }

    let currencyLabel = "INR (₹) — Indian Rupee"
    let storageDescription = "Offline Local Storage (SwiftData)"
}
