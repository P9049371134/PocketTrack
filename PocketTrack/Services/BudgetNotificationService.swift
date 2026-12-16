//
//  BudgetNotificationService.swift
//  PocketTrack
//
//  Offline local notification scheduler using `UNUserNotificationCenter` (no paid entitlements).
//

import Foundation
import UserNotifications

/// Explicit outcome from attempting to schedule a local budget threshold notification (F07).
nonisolated enum BudgetNotificationScheduleResult: Sendable, Equatable {
    case scheduled
    case deniedOrNotAuthorized
    case failed
}

/// Abstraction over local notification scheduling for testability and clean separation.
protocol BudgetNotificationScheduling: Sendable {
    func isAuthorized() async -> Bool
    func requestAuthorization() async -> Bool
    func scheduleBudgetAlert(
        identifier: String,
        title: String,
        body: String
    ) async -> BudgetNotificationScheduleResult
}

/// Offline local notification scheduler using `UNUserNotificationCenter` (no paid entitlements required).
final class LocalBudgetNotificationScheduler: BudgetNotificationScheduling, @unchecked Sendable {
    static let shared = LocalBudgetNotificationScheduler()

    private init() {}

    func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    func isAuthorized() async -> Bool {
        let status = await authorizationStatus()
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .notDetermined, .denied:
            return false
        @unknown default:
            return false
        }
    }

    func requestAuthorization() async -> Bool {
        do {
            return try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            return false
        }
    }

    func scheduleBudgetAlert(
        identifier: String,
        title: String,
        body: String
    ) async -> BudgetNotificationScheduleResult {
        guard await isAuthorized() else {
            return .deniedOrNotAuthorized
        }

        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)

        do {
            try await UNUserNotificationCenter.current().add(request)
            return .scheduled
        } catch {
            return .failed
        }
    }
}
