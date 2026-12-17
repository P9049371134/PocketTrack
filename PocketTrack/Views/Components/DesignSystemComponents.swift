//
//  DesignSystemComponents.swift
//  PocketTrack
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

// MARK: - Emerald Intelligence Signature Materials

/// Lightweight static monochrome grain tile cached once in memory (zero per-frame GPU cost).
struct StaticFineGrainOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    var opacity: Double = 0.025

    var body: some View {
        if !reduceTransparency, let tile = Self.cachedTile {
            Image(uiImage: tile)
                .resizable(resizingMode: .tile)
                .opacity(opacity)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    #if canImport(UIKit)
    private static let cachedTile: UIImage? = {
        let size = 64
        var bytes = [UInt8](repeating: 0, count: size * size)
        var seed: UInt64 = 0x5EED_8301
        for i in bytes.indices {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            bytes[i] = UInt8((seed >> 33) & 0xFF)
        }
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
              let cgImage = CGImage(
                  width: size,
                  height: size,
                  bitsPerComponent: 8,
                  bitsPerPixel: 8,
                  bytesPerRow: size,
                  space: colorSpace,
                  bitmapInfo: CGBitmapInfo(rawValue: 0),
                  provider: provider,
                  decode: nil,
                  shouldInterpolate: false,
                  intent: .defaultIntent
              ) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }()
    #else
    private static let cachedTile: UIImage? = nil
    #endif
}

/// Static atmospheric backdrop concentrated near the top of the canvas
/// matching the user's selected style and fading cleanly into `AppTheme.canvas`
/// so financial figures remain crisp.
struct EmeraldFlowBackdrop: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Bindable private var appearanceSettings = AppAppearanceSettings.shared

    var body: some View {
        let style = appearanceSettings.backdropStyle

        ZStack(alignment: .top) {
            AppTheme.canvas
                .ignoresSafeArea()

            if !reduceTransparency {
                GeometryReader { geo in
                    let height = min(geo.size.height * 0.44, 380)

                    ZStack(alignment: .top) {
                        RadialGradient(
                            colors: primaryColors(for: style),
                            center: UnitPoint(x: style == .midnightAurora ? 0.56 : 0.72, y: style == .midnightAurora ? 0.14 : 0.06),
                            startRadius: 12,
                            endRadius: max(geo.size.width * 0.95, 280)
                        )
                        .frame(height: height)

                        if style != .emeraldSilk {
                            RadialGradient(
                                colors: [
                                    Color(hex: colorScheme == .dark ? "#0EA5E9" : "#38BDF8")
                                        .opacity(colorScheme == .dark ? 0.10 : 0.08),
                                    Color.clear
                                ],
                                center: UnitPoint(x: 0.24, y: 0.10),
                                startRadius: 8,
                                endRadius: max(geo.size.width * 0.65, 210)
                            )
                            .frame(height: height)
                        }

                        if style == .emeraldSilk || style == .auroraSilk {
                            EmeraldFlowRibbonShape()
                                .stroke(
                                    LinearGradient(
                                        colors: [
                                            AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.20 : 0.13),
                                            AppTheme.brandEmerald.opacity(0.04),
                                            Color.clear
                                        ],
                                        startPoint: .topTrailing,
                                        endPoint: .bottomLeading
                                    ),
                                    lineWidth: style == .auroraSilk ? 1.5 : 1.25
                                )
                                .frame(height: height * 0.72)
                        }

                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: AppTheme.canvas.opacity(0.08), location: 0.42),
                                .init(color: AppTheme.canvas.opacity(0.28), location: 0.64),
                                .init(color: AppTheme.canvas.opacity(0.68), location: 0.84),
                                .init(color: AppTheme.canvas.opacity(0.94), location: 0.95),
                                .init(color: AppTheme.canvas, location: 1.0)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: height)
                    }
                }
                .ignoresSafeArea()
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func primaryColors(for style: EmeraldSilkVariation) -> [Color] {
        switch style {
        case .emeraldSilk:
            return [
                AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.09),
                AppTheme.atmosphericSurface.opacity(colorScheme == .dark ? 0.42 : 0.28),
                Color.clear
            ]
        case .midnightAurora:
            return [
                Color(hex: colorScheme == .dark ? "#10B981" : "#34D399").opacity(colorScheme == .dark ? 0.20 : 0.12),
                Color(hex: colorScheme == .dark ? "#0D3B46" : "#D6EFE8").opacity(colorScheme == .dark ? 0.46 : 0.34),
                Color.clear
            ]
        case .auroraSilk:
            return [
                AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.22 : 0.12),
                Color(hex: colorScheme == .dark ? "#0B3A32" : "#CEECE0").opacity(colorScheme == .dark ? 0.48 : 0.32),
                Color.clear
            ]
        }
    }
}

private struct EmeraldFlowRibbonShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX - 24, y: rect.height * 0.56))
        path.addCurve(
            to: CGPoint(x: rect.maxX + 24, y: rect.height * 0.14),
            control1: CGPoint(x: rect.width * 0.32, y: rect.height * 0.78),
            control2: CGPoint(x: rect.width * 0.68, y: rect.height * 0.04)
        )
        return path
    }
}

// MARK: - Section Headers, Metric Views & Budget Progress

/// Editorial section header with optional trailing link or metadata.
struct FinancialSectionHeader: View {
    let title: String
    var subtitle: String? = nil
    var actionTitle: String? = nil
    var useEditorialFont: Bool = false
    var action: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(useEditorialFont ? AppTheme.Typography.editorialSection : AppTheme.Typography.sectionTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }

            Spacer()

            if let actionTitle, let action {
                Button(actionTitle, action: action)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, AppTheme.Spacing.xs)
    }
}

/// Compact vertical financial metric column used inside divided summary rows.
struct FinancialMetricColumn: View {
    let label: String
    var systemImage: String? = nil
    let amount: Decimal
    var signed: Bool = false
    var colorOverride: Color? = nil
    var font: Font = AppTheme.Typography.primaryMetric

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            if let systemImage {
                Label(label, systemImage: systemImage)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            } else {
                Text(label)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            AmountText(
                amount: amount,
                signed: signed,
                colorOverride: colorOverride,
                font: font
            )
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Neutral / Amber / Red budget progress indicator avoiding decorative rainbow styling.
struct QuietBudgetProgressRow: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let evaluation: BudgetEvaluation
    var isPrivacyMasked: Bool = false

    private var barTint: Color {
        switch evaluation.alertState {
        case .normal: return AppTheme.brandEmerald
        case .warning80: return AppTheme.warning
        case .exceeded100: return AppTheme.negative
        }
    }

    private var statusIcon: String {
        switch evaluation.alertState {
        case .normal: return "checkmark.circle"
        case .warning80: return "exclamationmark.triangle.fill"
        case .exceeded100: return "exclamationmark.octagon.fill"
        }
    }

    private var statusText: String {
        switch evaluation.alertState {
        case .normal:
            return "\(INRFormatter.string(from: evaluation.remaining)) left"
        case .warning80:
            return "Near limit · \(INRFormatter.string(from: evaluation.remaining)) left"
        case .exceeded100:
            return "Exceeded by \(INRFormatter.string(from: max(.zero, evaluation.spent - evaluation.limit)))"
        }
    }

    private var progressFraction: Double {
        let ratio = NSDecimalNumber(decimal: evaluation.usagePercentage).doubleValue / 100.0
        return min(max(ratio, 0), 1)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                Text(evaluation.title)
                    .font(AppTheme.Typography.rowTitle)
                    .foregroundStyle(AppTheme.textPrimary)
                    .lineLimit(1)

                Spacer()

                Text(
                    isPrivacyMasked
                        ? "•••• / ••••"
                        : "\(INRFormatter.string(from: evaluation.spent)) / \(INRFormatter.string(from: evaluation.limit))"
                )
                .font(AppTheme.Typography.caption.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AppTheme.controlBackground)
                    Capsule()
                        .fill(barTint)
                        .frame(width: max(0, geo.size.width * progressFraction))
                        .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: progressFraction)
                }
            }
            .frame(height: 6)

            HStack(spacing: 4) {
                Image(systemName: statusIcon)
                    .font(.caption2)
                Text(isPrivacyMasked ? "Budget amounts hidden" : statusText)
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(evaluation.alertState == .normal ? AppTheme.textSecondary : barTint)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Applies native Liquid Glass on floating action controls where iOS 26+ supports it,
/// gracefully degrading when Reduce Transparency is enabled or on earlier builds.
struct InteractiveControlGlassModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    let fallbackFill: Color

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), !reduceTransparency {
            content
                .glassEffect(.regular.interactive(), in: shape)
        } else {
            content
                .background(shape.fill(fallbackFill))
                .overlay(shape.strokeBorder(AppTheme.separator, lineWidth: 0.6))
        }
    }
}

extension View {
    func interactiveControlGlass<S: InsettableShape>(
        in shape: S = Capsule(),
        fallbackFill: Color = AppTheme.surface
    ) -> some View {
        modifier(InteractiveControlGlassModifier(shape: shape, fallbackFill: fallbackFill))
    }
}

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
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    var subtitle: String? = nil
    var tint: Color = AppTheme.brandEmerald
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        VStack(spacing: AppTheme.Spacing.sm) {
            Divider()
                .overlay(AppTheme.separator)

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.horizontal, AppTheme.Spacing.lg)
            }

            Button(action: action) {
                Text(title)
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(
                        isDisabled
                            ? AppTheme.textSecondary
                            : AppTheme.contrastingForeground(for: tint, colorScheme: colorScheme)
                    )
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
            }
            .buttonStyle(.borderedProminent)
            .tint(isDisabled ? AppTheme.textTertiary.opacity(0.45) : tint)
            .disabled(isDisabled)
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.bottom, AppTheme.Spacing.md)
        }
        .background(AppTheme.surface.opacity(0.96))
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
                                RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                    .fill(isSelected ? AppTheme.brandEmerald.opacity(0.14) : AppTheme.controlBackground)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                    .strokeBorder(isSelected ? AppTheme.brandEmerald : Color.clear, lineWidth: 1.5)
                            )
                            .foregroundStyle(isSelected ? AppTheme.brandEmerald : AppTheme.textPrimary)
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

/// Compact category selector grid keeping colors on symbols and selection ring + checkmark badge.
struct CategorySelectorGrid: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption2) private var checkmarkBadgeSize: CGFloat = 11
    let categories: [Category]
    @Binding var selectedCategory: Category?

    var body: some View {
        SummaryCardView(padding: AppTheme.Spacing.md) {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                HStack {
                    Text("Category")
                        .font(AppTheme.Typography.fieldLabel)
                        .foregroundStyle(AppTheme.textSecondary)
                    Spacer()
                    if let selected = selectedCategory {
                        let selectedTint = AppTheme.accessibleCategoryTint(hex: selected.colorHex, colorScheme: colorScheme)
                        HStack(spacing: 4) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption2)
                                .foregroundStyle(selectedTint)
                            Text(selected.name)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.textPrimary)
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
                        .foregroundStyle(AppTheme.textSecondary)
                } else {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                            GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                            GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
                        ],
                        spacing: AppTheme.Spacing.sm
                    ) {
                        ForEach(categories) { category in
                            let isSelected = selectedCategory?.id == category.id
                            let tint = AppTheme.accessibleCategoryTint(hex: category.colorHex, colorScheme: colorScheme)
                            let symbol = CategoryCatalog.safeSymbolName(category.iconName)

                            Button {
                                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                                    selectedCategory = category
                                }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: symbol)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(isSelected ? tint : tint.opacity(0.9))
                                        .frame(width: 22, height: 22)
                                        .background(
                                            Circle()
                                                .fill(tint.opacity(colorScheme == .dark ? 0.18 : 0.12))
                                        )

                                    Text(category.isArchived ? "\(category.name) · Arc" : category.name)
                                        .font(.caption2.weight(isSelected ? .semibold : .medium))
                                        .foregroundStyle(AppTheme.textPrimary)
                                        .multilineTextAlignment(.leading)
                                        .lineLimit(2)
                                        .minimumScaleFactor(0.75)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .frame(maxWidth: .infinity, minHeight: 46)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 4)
                                .background(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                        .fill(isSelected ? tint.opacity(colorScheme == .dark ? 0.14 : 0.08) : AppTheme.controlBackground.opacity(0.55))
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                        .strokeBorder(isSelected ? tint : AppTheme.separator.opacity(0.5), lineWidth: isSelected ? 1.5 : 0.5)
                                )
                                .overlay(alignment: .topTrailing) {
                                    if isSelected {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: checkmarkBadgeSize, weight: .bold))
                                            .foregroundStyle(tint)
                                            .padding(4)
                                    }
                                }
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

// MARK: - Stage D Shared Emerald Intelligence Components

/// Editorial serif section header matching the open Emerald Intelligence hierarchy.
struct EditorialSectionHeader<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(AppTheme.Typography.sectionTitle)
                    .foregroundStyle(AppTheme.textPrimary)

                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }

            Spacer(minLength: AppTheme.Spacing.sm)

            trailing()
        }
        .accessibilityElement(children: .contain)
    }
}

/// Hairline editorial separator for cardless ledger lists and grouped sections.
struct EmeraldSectionDivider: View {
    var leadingInset: CGFloat = 0

    var body: some View {
        Rectangle()
            .fill(AppTheme.separator.opacity(0.65))
            .frame(height: 0.5)
            .padding(.leading, leadingInset)
            .accessibilityHidden(true)
    }
}

/// Privacy-aware currency display with numeric rolling transitions and safe VoiceOver masking.
struct PrivacyMaskedAmountText: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let amount: Decimal
    var signed: Bool = false
    var colorOverride: Color? = nil
    var font: Font = AppTheme.Typography.rowAmount
    var isPrivacyMasked: Bool = false
    var maskedPlaceholder: String = "••••"

    var body: some View {
        Group {
            if isPrivacyMasked {
                Text(maskedPlaceholder)
                    .font(font)
                    .foregroundStyle(colorOverride ?? AppTheme.textSecondary)
                    .accessibilityLabel("Amount hidden")
            } else {
                AmountText(
                    amount: amount,
                    signed: signed,
                    colorOverride: colorOverride,
                    font: font
                )
                .contentTransition(reduceMotion ? .identity : .numericText())
            }
        }
    }
}

/// Prominent editorial amount input shared across Personal, Quick Add, Friend Ledger, and Budget forms.
struct HeroAmountCaptureHeader: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    let label: String
    @Binding var amountText: String
    var accentColor: Color = AppTheme.brandEmerald
    var isFocused: FocusState<Bool>.Binding? = nil
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Text(label)
                .font(AppTheme.Typography.fieldLabel)
                .foregroundStyle(AppTheme.textSecondary)

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("₹")
                    .font(.system(size: 30, weight: .bold, design: .rounded))
                    .foregroundStyle(accentColor)

                Group {
                    if let isFocused {
                        TextField("0", text: $amountText)
                            .focused(isFocused)
                    } else {
                        TextField("0", text: $amountText)
                    }
                }
                .keyboardType(.decimalPad)
                .font(.system(size: 38, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
                .minimumScaleFactor(0.65)
            }

            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .padding(.vertical, AppTheme.Spacing.md)
        .padding(.horizontal, AppTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .strokeBorder(
                    contrast == .increased ? AppTheme.textSecondary : AppTheme.separator.opacity(colorScheme == .dark ? 0.65 : 0.9),
                    lineWidth: contrast == .increased ? 1.2 : 0.75
                )
        )
    }
}

/// Restrained Emerald celebration banner shown strictly once after a committed repayment settles a friend balance.
struct EmeraldSettlementCelebrationBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    let friendName: String
    let isPrivacyMasked: Bool
    let onDismiss: () -> Void

    @State private var ringScale: CGFloat = 0.85

    var body: some View {
        HStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                Circle()
                    .fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.20 : 0.14))
                    .frame(width: 40, height: 40)
                    .scaleEffect(reduceMotion ? 1.0 : ringScale)

                Image(systemName: "checkmark.seal.fill")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(AppTheme.brandEmerald)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Settled with \(friendName)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)

                Text(isPrivacyMasked ? "Outstanding balance cleared" : "Balance is now \(INRFormatter.string(from: .zero))")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.brandEmerald)
            }

            Spacer(minLength: 8)

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(AppTheme.textSecondary)
                    .frame(width: 36, height: 36)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss settlement banner")
        }
        .padding(.horizontal, AppTheme.Spacing.md)
        .padding(.vertical, AppTheme.Spacing.sm + 2)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .fill(AppTheme.atmosphericSurface.opacity(colorScheme == .dark ? 0.95 : 1.0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous)
                .strokeBorder(AppTheme.brandEmerald.opacity(0.45), lineWidth: 1)
        )
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(AppMotion.spring(false)) {
                ringScale = 1.04
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

struct TabBarSafeAreaBottomPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 {
            value = next
        }
    }
}

private struct HidesFloatingEmeraldOrbModifier: ViewModifier {
    @State private var suppressionToken = UUID()

    func body(content: Content) -> some View {
        content
            .onAppear {
                DeepLinkRouter.shared.beginOrbSuppression(token: suppressionToken)
            }
            .onDisappear {
                DeepLinkRouter.shared.endOrbSuppression(token: suppressionToken)
            }
    }
}

private struct PublishesTabBarSafeAreaModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { geo in
                    Color.clear
                        .preference(
                            key: TabBarSafeAreaBottomPreferenceKey.self,
                            value: isActive ? geo.safeAreaInsets.bottom : 0
                        )
                }
            )
    }
}

private struct TracksOrbScrollMotionModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, newPhase in
                let moving = newPhase.isScrolling
                if DeepLinkRouter.shared.isPrimaryScrollInMotion != moving {
                    DeepLinkRouter.shared.isPrimaryScrollInMotion = moving
                }
            }
            .onDisappear {
                if DeepLinkRouter.shared.isPrimaryScrollInMotion {
                    DeepLinkRouter.shared.isPrimaryScrollInMotion = false
                }
            }
    }
}

extension View {
    /// Reserves clean scrollable clearance inside scroll containers above the floating orb.
    func emeraldOrbScrollClearance(_ height: CGFloat = 88) -> some View {
        self.safeAreaPadding(.bottom, height)
    }

    /// Automatically hides the global floating Emerald Orb while this screen is visible
    /// (Settings, editing flows, detail views, category managers, and budgets).
    func hidesFloatingEmeraldOrb() -> some View {
        self.modifier(HidesFloatingEmeraldOrbModifier())
    }

    /// Reports the active tab root's unmodified bottom safe-area inset (window + tab bar chrome),
    /// placed strictly outside internal scroll clearance modifiers so `MainTabView` never double-counts.
    func publishesTabBarSafeArea(isActive: Bool = true) -> some View {
        self.modifier(PublishesTabBarSafeAreaModifier(isActive: isActive))
    }

    /// Dim/yield the floating orb slightly while the user is actively dragging through lists.
    func tracksOrbScrollMotion() -> some View {
        self.modifier(TracksOrbScrollMotionModifier())
    }
}
