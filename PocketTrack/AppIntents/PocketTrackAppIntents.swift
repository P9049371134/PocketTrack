//
//  PocketTrackAppIntents.swift
//  PocketTrack
//

import AppIntents
import Foundation
import SwiftData

/// App Intents enum mapping cleanly to PocketTrack's `TransactionType` and friend ledger directions.
enum ShortcutTransactionType: String, AppEnum, Sendable {
    case expense
    case income
    case friendPayment
    case friendBorrowed
    case friendRepayment

    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Transaction Type"
    }

    nonisolated static var caseDisplayRepresentations: [ShortcutTransactionType: DisplayRepresentation] {
        [
            .expense: "Expense",
            .income: "Income",
            .friendPayment: "Friend Loan (Lent)",
            .friendBorrowed: "Friend Loan (Borrowed)",
            .friendRepayment: "Friend Repayment"
        ]
    }

    nonisolated var domainType: TransactionType {
        switch self {
        case .expense: return .expense
        case .income: return .income
        case .friendPayment, .friendBorrowed: return .friendPayment
        case .friendRepayment: return .friendRepayment
        }
    }
}

/// App Intents enum mapping cleanly to PocketTrack's `PaymentMethod`.
enum ShortcutPaymentMethod: String, AppEnum, Sendable {
    case upi
    case cash

    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Payment Method"
    }

    nonisolated static var caseDisplayRepresentations: [ShortcutPaymentMethod: DisplayRepresentation] {
        [
            .upi: "UPI",
            .cash: "Cash"
        ]
    }

    nonisolated var domainMethod: PaymentMethod {
        switch self {
        case .upi: return .upi
        case .cash: return .cash
        }
    }
}

/// Shortcuts entity representing a persisted `Friend` contact.
struct FriendAppEntity: AppEntity, Sendable {
    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Friend"
    }

    nonisolated static let defaultQuery = FriendAppEntityQuery()

    let id: UUID
    let name: String

    nonisolated var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }
}

struct FriendAppEntityQuery: EntityQuery {
    @MainActor
    static func resolveEntities(
        for identifiers: [UUID]? = nil,
        container: ModelContainer? = nil,
        isAppLockEnabled: Bool? = nil
    ) -> [FriendAppEntity] {
        let resolvedLockEnabled = isAppLockEnabled ?? AppLockController.shared.isAppLockEnabled
        let resolvedContainer = container ?? PersistenceController.activeContainer
        guard !resolvedLockEnabled,
              let context = resolvedContainer?.mainContext else {
            return []
        }
        let friends = (try? context.fetch(FetchDescriptor<Friend>(sortBy: [SortDescriptor(\.name)]))) ?? []
        if let identifiers {
            let idSet = Set(identifiers)
            return friends
                .filter { idSet.contains($0.id) }
                .map { FriendAppEntity(id: $0.id, name: $0.name) }
        }
        return friends.map { FriendAppEntity(id: $0.id, name: $0.name) }
    }

    func entities(for identifiers: [UUID]) async throws -> [FriendAppEntity] {
        await MainActor.run {
            Self.resolveEntities(for: identifiers)
        }
    }

    func suggestedEntities() async throws -> [FriendAppEntity] {
        await MainActor.run {
            Self.resolveEntities()
        }
    }
}

/// Opens PocketTrack directly on the one-handed Quick Add screen without auto-saving.
struct OpenQuickAddIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Open Quick Add"
    nonisolated static let description = IntentDescription(
        "Opens PocketTrack's Quick Add screen with optional prefilled transaction details for your confirmation."
    )
    nonisolated static var openAppWhenRun: Bool { true }

    @Parameter(title: "Transaction Type")
    var transactionType: ShortcutTransactionType?

    @Parameter(title: "Amount (INR)")
    var amount: String?

    @Parameter(title: "Payment Method")
    var paymentMethod: ShortcutPaymentMethod?

    @Parameter(title: "Category")
    var categoryName: String?

    @Parameter(title: "Friend")
    var friend: FriendAppEntity?

    @Parameter(title: "Note")
    var note: String?

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("Open Quick Add \(\.$transactionType) \(\.$amount)") {
            \.$paymentMethod
            \.$categoryName
            \.$friend
            \.$note
        }
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let context = PersistenceController.activeContainer?.mainContext else {
            return .result()
        }
        let draft = QuickAddURLParser.buildDraft(
            rawType: transactionType?.domainType.rawValue,
            rawAmount: amount,
            rawPaymentMethod: paymentMethod?.rawValue,
            rawCategory: categoryName,
            rawFriendID: friend?.id.uuidString,
            rawNote: note,
            in: context
        )
        DeepLinkRouter.shared.presentQuickAdd(draft)
        return .result()
    }
}

/// Prepares a transaction via Shortcuts and requires explicit confirmation before saving to SwiftData.
struct LogTransactionIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Log Transaction"
    nonisolated static let description = IntentDescription(
        "Validates an INR transaction or friend ledger entry and asks for confirmation before saving offline."
    )

    @Parameter(title: "Transaction Type", default: .expense)
    var transactionType: ShortcutTransactionType

    @Parameter(title: "Amount (INR)")
    var amount: String

    @Parameter(title: "Payment Method", default: .upi)
    var paymentMethod: ShortcutPaymentMethod

    @Parameter(title: "Category")
    var categoryName: String?

    @Parameter(title: "Friend")
    var friend: FriendAppEntity?

    @Parameter(title: "Note")
    var note: String?

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("Log \(\.$transactionType) of ₹\(\.$amount) via \(\.$paymentMethod)") {
            \.$categoryName
            \.$friend
            \.$note
        }
    }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let appLockEnabled = await MainActor.run {
            AppLockController.shared.isAppLockEnabled
        }
        if appLockEnabled {
            throw IntentError.validation(
                "App Lock is enabled in PocketTrack. Open and unlock PocketTrack to log transactions securely."
            )
        }

        let requestedType = transactionType
        let domainType = requestedType.domainType
        let domainMethod = paymentMethod.domainMethod

        let validAmount: Decimal
        switch DecimalAmountParser.parse(amount) {
        case .success(let parsed):
            validAmount = parsed
        case .failure(let error):
            throw IntentError.validation(error.localizedDescription)
        }

        if let validationError = FinancialValidationService.validateAmount(validAmount) {
            throw IntentError.validation(validationError.localizedDescription)
        }

        let confirmationText: String = try await MainActor.run {
            guard let context = PersistenceController.activeContainer?.mainContext else {
                throw IntentError.validation("PocketTrack database could not be opened. Open PocketTrack to recover storage.")
            }
            let formattedAmount = INRFormatter.string(from: validAmount)

            if domainType.isPersonalTransaction {
                let categoryLabel: String
                if let trimmedCategory = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !trimmedCategory.isEmpty {
                    switch QuickAddURLParser.resolveCategory(matching: trimmedCategory, for: domainType, in: context) {
                    case .matched(let matched):
                        categoryLabel = matched.name
                    case .archived(let archived):
                        throw IntentError.validation("Category \"\(archived.name)\" is archived and cannot be assigned to new transactions.")
                    case .incompatible(let other):
                        throw IntentError.validation("Category \"\(other.name)\" does not apply to \(domainType.displayName) transactions.")
                    case .notFound:
                        throw IntentError.validation("Category \"\(trimmedCategory)\" was not found.")
                    }
                } else {
                    categoryLabel = domainType.displayName
                }
                return "Save \(formattedAmount) \(domainType.displayName) via \(domainMethod.displayName) (\(categoryLabel))?"
            } else {
                guard let friendEntity = friend,
                      let matchedFriend = QuickAddURLParser.findFriend(id: friendEntity.id, in: context) else {
                    throw IntentError.validation(FriendLedgerService.LedgerError.missingFriend.localizedDescription)
                }

                let ledgerKind = Self.resolveLedgerKind(for: requestedType, friend: matchedFriend)
                if let ledgerError = FriendLedgerService.validateRepayment(
                    amount: validAmount,
                    kind: ledgerKind,
                    baselineBalance: matchedFriend.balance,
                    allowExcessAsAdvance: false
                ) {
                    throw IntentError.validation(ledgerError.localizedDescription)
                }

                return "Save \(formattedAmount) \(ledgerKind.displayName) with \(matchedFriend.name) via \(domainMethod.displayName)?"
            }
        }

        try await requestConfirmation(dialog: IntentDialog("\(confirmationText)"))

        let savedMessage: String = try await MainActor.run {
            guard let context = PersistenceController.activeContainer?.mainContext else {
                throw IntentError.validation("PocketTrack database could not be opened. Open PocketTrack to recover storage.")
            }
            let cleanNote = QuickAddURLParser.sanitizeNote(note)

            if domainType.isPersonalTransaction {
                var matchedCategory: Category?
                if let trimmedCategory = categoryName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !trimmedCategory.isEmpty {
                    guard let resolved = QuickAddURLParser.findCategory(matching: trimmedCategory, for: domainType, in: context) else {
                        throw IntentError.validation("Selected category is archived, incompatible, or no longer exists.")
                    }
                    matchedCategory = resolved
                }
                try QuickAddService.savePersonalTransaction(
                    amount: validAmount,
                    type: domainType,
                    paymentMethod: domainMethod,
                    category: matchedCategory,
                    note: cleanNote,
                    date: .now,
                    in: context
                )
                return "Saved \(INRFormatter.string(from: validAmount)) \(domainType.displayName) via \(domainMethod.displayName)."
            } else {
                guard let friendEntity = friend,
                      let matchedFriend = QuickAddURLParser.findFriend(id: friendEntity.id, in: context) else {
                    throw IntentError.validation(FriendLedgerService.LedgerError.missingFriend.localizedDescription)
                }

                let ledgerKind = Self.resolveLedgerKind(for: requestedType, friend: matchedFriend)
                try QuickAddService.saveFriendTransaction(
                    friend: matchedFriend,
                    amount: validAmount,
                    ledgerKind: ledgerKind,
                    paymentMethod: domainMethod,
                    note: cleanNote,
                    date: .now,
                    allowExcessAsAdvance: false,
                    in: context
                )
                return "Saved \(INRFormatter.string(from: validAmount)) \(ledgerKind.displayName) with \(matchedFriend.name)."
            }
        }

        return .result(dialog: IntentDialog("\(savedMessage)"))
    }

    @MainActor
    private static func resolveLedgerKind(
        for shortcutType: ShortcutTransactionType,
        friend: Friend
    ) -> FriendLedgerEntryKind {
        switch shortcutType {
        case .friendBorrowed:
            return .payable
        case .friendPayment:
            return .receivable
        case .friendRepayment:
            return friend.balance < .zero ? .repaymentToFriend : .repaymentFromFriend
        case .expense, .income:
            return .receivable
        }
    }

    enum IntentError: Swift.Error, CustomLocalizedStringResourceConvertible {
        case validation(String)

        var localizedStringResource: LocalizedStringResource {
            switch self {
            case .validation(let message):
                return "\(message)"
            }
        }
    }
}

/// Opens PocketTrack's Smart Add natural-language parser without auto-saving.
struct OpenSmartAddIntent: AppIntent {
    nonisolated static let title: LocalizedStringResource = "Open Smart Add"
    nonisolated static let description = IntentDescription(
        "Opens PocketTrack's Smart Add screen and optionally pre-fills a natural-language transaction description for your review and confirmation."
    )
    nonisolated static var openAppWhenRun: Bool { true }

    @Parameter(title: "Transaction Description")
    var descriptionText: String?

    nonisolated static var parameterSummary: some ParameterSummary {
        Summary("Prepare Smart Add \(\.$descriptionText)")
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let sanitized = NaturalLanguageDraftParser.sanitizeInputText(descriptionText ?? "")
        let trimmedWarning: String? = (descriptionText?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) > NaturalLanguageDraftParser.maxInputLength
            ? "Description exceeded \(NaturalLanguageDraftParser.maxInputLength) characters and was trimmed."
            : nil

        DeepLinkRouter.shared.presentSmartAdd(
            SmartAddLaunchRequest(
                initialText: sanitized,
                warningMessage: trimmedWarning
            )
        )
        return .result()
    }
}

/// Exposes PocketTrack actions in the iOS Shortcuts app and Back Tap picker.
struct PocketTrackShortcuts: AppShortcutsProvider {
    nonisolated static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: OpenSmartAddIntent(),
            phrases: [
                "Open Smart Add in \(.applicationName)",
                "Describe an expense in \(.applicationName)",
                "Prepare a transaction in \(.applicationName)"
            ],
            shortTitle: "Smart Add",
            systemImageName: "sparkles"
        )
        AppShortcut(
            intent: OpenQuickAddIntent(),
            phrases: [
                "Quick Add in \(.applicationName)",
                "Open Quick Add in \(.applicationName)"
            ],
            shortTitle: "Quick Add",
            systemImageName: "bolt.circle.fill"
        )
        AppShortcut(
            intent: LogTransactionIntent(),
            phrases: [
                "Log transaction in \(.applicationName)",
                "Add expense in \(.applicationName)"
            ],
            shortTitle: "Log Transaction",
            systemImageName: "indianrupeesign.circle.fill"
        )
    }
}
