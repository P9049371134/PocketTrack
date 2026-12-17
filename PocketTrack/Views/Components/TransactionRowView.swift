//
//  TransactionRowView.swift
//  PocketTrack
//
//  Reusable premium financial row for personal and friend-ledger transactions.
//  Separates title + right-aligned amount on line 1 from readable category / friend
//  metadata + concise date/time on line 2, adapting cleanly for Accessibility Dynamic Type.
//

import SwiftUI

struct TransactionRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let transaction: Transaction
    var isPrivacyMasked: Bool = false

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
        return transaction.type.isPersonalTransaction
            ? AppTheme.brandEmerald
            : AppTheme.balanceColor(for: signedDisplayAmount)
    }

    private var primaryTitle: String {
        let trimmedNote = transaction.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedNote.isEmpty {
            return trimmedNote
        }
        if let categoryName = transaction.category?.name {
            return categoryName
        }
        if let friendName = associatedFriend?.name {
            return friendName
        }
        return transaction.type.displayName
    }

    private var subtitleText: String {
        let method = transaction.paymentMethod.displayName
        if transaction.type.isPersonalTransaction {
            let category = transaction.category?.name ?? transaction.type.displayName
            return "\(category) · \(method)"
        }
        let ledgerKind = friendDirectionShortLabel
        if let friendName = associatedFriend?.name {
            return "\(friendName) · \(ledgerKind) · \(method)"
        }
        return "\(ledgerKind) · \(method)"
    }

    private var friendDirectionShortLabel: String {
        switch transaction.type {
        case .friendPayment:
            return transaction.ledgerEntry?.kind == .repaymentToFriend ? "You returned" : "You paid"
        case .friendRepayment:
            return transaction.ledgerEntry?.kind == .payable ? "Borrowed" : "Repaid you"
        case .expense, .income:
            return transaction.type.displayName
        }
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

    private var hasReceiptPhoto: Bool {
        transaction.type == .expense
            && AttachmentStorageService.shared.fileExists(filename: transaction.receiptPhotoFilename)
    }

    private var formattedTimestamp: String {
        transaction.date.formatted(.dateTime.day().month(.abbreviated).hour().minute())
    }

    var body: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.md) {
            leadingAvatar

            VStack(alignment: .leading, spacing: 4) {
                if dynamicTypeSize.isAccessibilitySize {
                    Text(primaryTitle)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                        .lineLimit(2)

                    amountView
                        .frame(maxWidth: .infinity, alignment: .leading)

                    subtitleRow

                    Text(formattedTimestamp)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(AppTheme.textSecondary)
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                        Text(primaryTitle)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(AppTheme.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Spacer(minLength: 8)

                        amountView
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(2)
                    }

                    HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
                        subtitleRow
                            .layoutPriority(1)

                        Spacer(minLength: 6)

                        Text(formattedTimestamp)
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(AppTheme.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    @ViewBuilder
    private var leadingAvatar: some View {
        if !transaction.type.isPersonalTransaction, let friend = associatedFriend {
            FriendAvatarView(
                name: friend.name,
                photoFilename: friend.profilePhotoFilename,
                accentColor: AppTheme.balanceColor(for: signedDisplayAmount),
                size: 40
            )
            .accessibilityHidden(true)
        } else {
            ZStack {
                Circle()
                    .fill(badgeColor.opacity(colorScheme == .dark ? 0.16 : 0.12))
                    .frame(width: 40, height: 40)

                Image(systemName: iconName)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(badgeColor)
            }
            .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var amountView: some View {
        if isPrivacyMasked {
            Text("••••")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
        } else {
            AmountText(
                amount: signedDisplayAmount,
                signed: true,
                font: .subheadline.weight(.semibold)
            )
            .lineLimit(1)
        }
    }

    private var subtitleRow: some View {
        HStack(spacing: 4) {
            Text(subtitleText)
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .truncationMode(.tail)

            if hasReceiptPhoto {
                Image(systemName: "doc.text.image")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
                    .fixedSize()
            }
        }
    }

    private var accessibilitySummary: String {
        let amt = isPrivacyMasked ? "amount hidden" : INRFormatter.string(from: signedDisplayAmount, signed: true)
        let dateText = transaction.date.formatted(.dateTime.day().month(.wide).hour().minute())
        let receiptNote = hasReceiptPhoto ? ", has receipt photo" : ""
        return "\(primaryTitle), \(subtitleText), \(amt), \(dateText)\(receiptNote)"
    }
}
