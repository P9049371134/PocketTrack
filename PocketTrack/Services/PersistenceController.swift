//
//  PersistenceController.swift
//  PocketTrack
//
//  Manages offline-first SwiftData ModelContainer startup safely without fatalError
//  or destructive store deletion on initialization failures.
//

import Foundation
import Observation
import SwiftData

/// Safe non-sensitive diagnostic summary produced if SwiftData fails to initialize at launch.
nonisolated struct StoreDiagnosticReport: Sendable, Equatable {
    let generatedAt: Date
    let errorDomain: String
    let errorCode: Int
    let errorSummary: String
    let storeExistsOnDisk: Bool
    let storeFileSizeBytes: Int64
    let attachmentsDirectoryExists: Bool

    func formattedTextReport() -> String {
        let iso = ISO8601DateFormatter().string(from: generatedAt)
        return """
        PocketTrack Database Startup Diagnostics
        Generated: \(iso)
        Error Domain: \(errorDomain)
        Error Code: \(errorCode)
        Details: \(errorSummary)
        SQLite Store Present: \(storeExistsOnDisk ? "Yes" : "No")
        SQLite Store Bytes: \(storeFileSizeBytes)
        Attachments Folder Present: \(attachmentsDirectoryExists ? "Yes" : "No")
        Data Integrity Status: Existing database and attachments were preserved untouched.
        """
    }
}

/// Coordinates safe `ModelContainer` startup and retryable recovery UI state.
@Observable
@MainActor
final class PersistenceBootstrapController {
    enum StartupState {
        case ready(ModelContainer)
        case failed(StoreDiagnosticReport)
    }

    static let shared = PersistenceBootstrapController()

    private(set) var state: StartupState
    private(set) var isRetrying = false
    private let containerFactory: @MainActor () throws -> ModelContainer

    var activeContainer: ModelContainer? {
        if case .ready(let container) = state {
            return container
        }
        return nil
    }

    init(
        containerFactory: (@MainActor () throws -> ModelContainer)? = nil
    ) {
        let resolvedFactory = containerFactory ?? Self.defaultContainerFactory
        self.containerFactory = resolvedFactory
        self.state = Self.attemptInitialization(using: resolvedFactory)
    }

    @discardableResult
    func retryInitialization() -> Bool {
        guard !isRetrying else { return false }
        isRetrying = true
        defer { isRetrying = false }

        let nextState = Self.attemptInitialization(using: containerFactory)
        state = nextState
        return activeContainer != nil
    }

    private static func defaultContainerFactory() throws -> ModelContainer {
        let modelConfiguration: ModelConfiguration
        if let isolatedURL = AppRuntimeIdentity.swiftDataStoreURL() {
            modelConfiguration = ModelConfiguration(
                schema: PersistenceController.schema,
                url: isolatedURL,
                cloudKitDatabase: .none
            )
        } else {
            modelConfiguration = ModelConfiguration(
                schema: PersistenceController.schema,
                isStoredInMemoryOnly: false,
                cloudKitDatabase: .none
            )
        }
        let container = try ModelContainer(
            for: PersistenceController.schema,
            configurations: [modelConfiguration]
        )
        _ = DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    private static func attemptInitialization(
        using factory: @MainActor () throws -> ModelContainer
    ) -> StartupState {
        do {
            let container = try factory()
            return .ready(container)
        } catch {
            return .failed(makeDiagnosticReport(for: error))
        }
    }

    static func makeDiagnosticReport(for error: Error, fileManager: FileManager = .default) -> StoreDiagnosticReport {
        let nsError = error as NSError
        let baseURL = AppRuntimeIdentity.applicationSupportBaseURL(fileManager: fileManager)
        let defaultStoreURL = AppRuntimeIdentity.swiftDataStoreURL(fileManager: fileManager)
            ?? baseURL.appendingPathComponent("default.store")
        let storeExists = fileManager.fileExists(atPath: defaultStoreURL.path)
        let storeSize: Int64 = {
            guard let attrs = try? fileManager.attributesOfItem(atPath: defaultStoreURL.path),
                  let size = attrs[.size] as? NSNumber else {
                return 0
            }
            return size.int64Value
        }()
        let attachmentsDirExists = fileManager.fileExists(atPath: AttachmentStorageService.shared.directoryURL.path)

        return StoreDiagnosticReport(
            generatedAt: .now,
            errorDomain: nsError.domain,
            errorCode: nsError.code,
            errorSummary: nsError.localizedDescription,
            storeExistsOnDisk: storeExists,
            storeFileSizeBytes: storeSize,
            attachmentsDirectoryExists: attachmentsDirExists
        )
    }
}

/// Provides the app schema and safe access to the initialized offline SwiftData `ModelContainer`.
@MainActor
enum PersistenceController {
    static let schema = Schema([
        Transaction.self,
        Category.self,
        Friend.self,
        FriendLedgerEntry.self,
        Budget.self,
        AICommittedActionRecord.self
    ])

    static var activeContainer: ModelContainer? {
        PersistenceBootstrapController.shared.activeContainer
    }
}
