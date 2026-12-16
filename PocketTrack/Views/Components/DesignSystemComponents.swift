//
//  DesignSystemComponents.swift
//  PocketTrack
//

import SwiftUI

/// Standardized inline validation or status message banner.
struct InlineNoticeView: View {
    enum Tone {
        case error
        case warning
        case info

        var tint: Color {
            switch self {
            case .error: return AppTheme.negative
            case .warning: return AppTheme.warning
            case .info: return AppTheme.brandEmerald
            }
        }

        var defaultIcon: String {
            switch self {
            case .error: return "exclamationmark.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            case .info: return "info.circle.fill"
            }
        }
    }

    let message: String
    var tone: Tone = .error
    var systemImage: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: AppTheme.Spacing.sm) {
            Image(systemName: systemImage ?? tone.defaultIcon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(tone.tint)
                .padding(.top, 1)

            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(tone.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                .fill(tone.tint.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                .strokeBorder(tone.tint.opacity(0.25), lineWidth: 0.75)
        )
        .accessibilityElement(children: .combine)
    }
}

/// Standardized sticky bottom bar with primary confirmation button for forms & modal sheets.
struct StickyActionBar: View {
    let title: String
    var subtitle: String? = nil
    var tint: Color = .accentColor
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Divider()

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, AppTheme.Spacing.lg)
            }

            Button(action: action) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(tint)
            .disabled(isDisabled)
            .padding(.horizontal, AppTheme.Spacing.lg)
            .padding(.bottom, AppTheme.Spacing.md)
        }
        .background(.bar)
    }
}

/// Shared UPI / Cash payment rail tile selector used across Transaction, Quick Add, and Ledger forms.
struct PaymentMethodSelectorCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: PaymentMethod

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Payment Method")
                    .font(AppTheme.Typography.fieldLabel)
                    .foregroundStyle(.secondary)

                HStack(spacing: AppTheme.Spacing.md) {
                    ForEach(PaymentMethod.allCases) { method in
                        let isSelected = selection == method
                        Button {
                            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                selection = method
                            }
                        } label: {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Image(systemName: method.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                Text(method.displayName)
                                    .font(.subheadline.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .fill(isSelected ? Color.accentColor.opacity(0.16) : AppTheme.controlBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                    .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : .primary)
                        }
                        .buttonStyle(TactileButtonStyle())
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityLabel("\(method.displayName) payment method")
                    }
                }
            }
        }
    }
}

/// Shared responsive 3-column category selector grid used in Transaction and Quick Add forms.
struct CategorySelectorGrid: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let categories: [Category]
    @Binding var selectedCategory: Category?

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                HStack {
                    Text("Category")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if let selected = selectedCategory {
                        let selectedTint = AppTheme.accessibleCategoryTint(hex: selected.colorHex, colorScheme: colorScheme)
                        HStack(spacing: 4) {
                            Text(selected.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(selectedTint)
                                .lineLimit(1)
                            if selected.isArchived {
                                Text("(Archived)")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(AppTheme.warning)
                            }
                        }
                    }
                }

                if categories.isEmpty {
                    Text("No active categories available. Create or restore one in Settings.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: AppTheme.Spacing.md),
                            GridItem(.flexible(), spacing: AppTheme.Spacing.md),
                            GridItem(.flexible(), spacing: AppTheme.Spacing.md)
                        ],
                        spacing: AppTheme.Spacing.md
                    ) {
                        ForEach(categories) { category in
                            let isSelected = selectedCategory?.id == category.id
                            let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
                            let symbol = CategoryCatalog.safeSymbolName(category.iconName)

                            Button {
                                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.18)) {
                                    selectedCategory = category
                                }
                            } label: {
                                VStack(spacing: 6) {
                                    Image(systemName: symbol)
                                        .font(.callout.weight(.semibold))
                                        .foregroundStyle(isSelected ? .white : tint)
                                        .frame(width: 34, height: 34)
                                        .background(
                                            Circle()
                                                .fill(isSelected ? tint : tint.opacity(colorScheme == .dark ? 0.22 : 0.14))
                                        )

                                    Text(category.isArchived ? "\(category.name) · Archived" : category.name)
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                }
                                .frame(maxWidth: .infinity, minHeight: 68)
                                .padding(.vertical, AppTheme.Spacing.sm)
                                .padding(.horizontal, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                        .fill(isSelected ? tint.opacity(0.12) : AppTheme.controlBackground.opacity(0.75))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.control, style: .continuous)
                                        .strokeBorder(isSelected ? tint : Color.clear, lineWidth: 1.5)
                                )
                            }
                            .buttonStyle(TactileButtonStyle())
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .accessibilityLabel(category.isArchived ? "\(category.name) archived category" : "\(category.name) category")
                        }
                    }
                }
            }
        }
    }
}
