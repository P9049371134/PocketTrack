//
//  TransactionRowView.swift
//  PocketTrack
//

import SwiftUI

/// Shared row presentation for a `Transaction` across Home and Transactions tabs.
struct TransactionRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    let transaction: Transaction

    private var iconName: String {
        if let rawIcon = transaction.category?.iconName {
            return CategoryCatalog.safeSymbolName(rawIcon)
        }
        return transaction.type.systemImage
    }

    private var badgeColor: Color {
        if let hex = transaction.category?.colorHex {
            return AppTheme.accessibleCategoryTint(hex: hex, colorScheme: colorScheme)
        }
        return transaction.type.isPersonalTransaction ? .accentColor : .secondary
    }

    private var primaryTitle: String {
        let trimmedNote = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            return trimmedNote
        }
        if let categoryName = transaction.category?.name {
            return categoryName
        }
        if let friendName = transaction.friend?.name {
            return "\(transaction.type.displayName) · \(friendName)"
        }
        return transaction.type.displayName
    }

    private var categoryLabel: String {
        if let categoryName = transaction.category?.name {
            return categoryName
        }
        if let friendName = transaction.friend?.name {
            return "\(transaction.type.displayName) · \(friendName)"
        }
        return transaction.type.displayName
    }

    private var signedDisplayAmount: Decimal {
        switch transaction.type {
        case .income, .friendRepayment:
            return transaction.amount
        case .expense, .friendPayment:
            return -transaction.amount
        }
    }

    private var associatedFriend: Friend? {
        transaction.friend ?? transaction.ledgerEntry?.friend
    }

    private var hasFriendProfilePhoto: Bool {
        guard !transaction.type.isPersonalTransaction,
              let filename = associatedFriend?.profilePhotoFilename else {
            return false
        }
        return AttachmentStorageService.shared.fileExists(filename: filename)
    }

    var body: some View {
        HStack(spacing: 12) {
            if hasFriendProfilePhoto, let friend = associatedFriend {
                FriendAvatarView(
                    name: friend.name,
                    photoFilename: friend.profilePhotoFilename,
                    accentColor: AppTheme.balanceColor(for: signedDisplayAmount),
                    size: 40
                )
            } else {
                ZStack {
                    Circle()
                        .fill(badgeColor.opacity(0.14))
                        .frame(width: 40, height: 40)

                    Image(systemName: iconName)
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(badgeColor)
                }
                .accessibilityHidden(true)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(primaryTitle)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 5) {
                    Text(categoryLabel)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Text("•")
                        .fixedSize(horizontal: true, vertical: false)
                        .layoutPriority(1)

                    PaymentMethodBadge(paymentMethod: transaction.paymentMethod)
                        .layoutPriority(1)

                    if transaction.type == .expense,
                       AttachmentStorageService.shared.fileExists(filename: transaction.receiptPhotoFilename) {
                        Image(systemName: "doc.text.image")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize()
                            .layoutPriority(1)
                            .accessibilityLabel("Has receipt photo")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 4) {
                AmountText(
                    amount: signedDisplayAmount,
                    signed: true,
                    font: .subheadline.weight(.semibold)
                )
                .lineLimit(1)

                Text(transaction.date, format: .dateTime.day().month(.abbreviated).hour().minute())
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            .layoutPriority(1)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
