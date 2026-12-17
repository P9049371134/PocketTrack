//
//  ReportsSpendingRingView.swift
//  PocketTrack
//
//  Signature Emerald Intelligence interactive SectorMark spending ring with
//  segment highlighting, center metric transition, Reset control, selection haptics,
//  category drill-down navigation, and complete privacy masking.
//

import Charts
import SwiftUI

struct ReportsSpendingRingView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let categories: [CategoryBreakdownItem]
    let totalExpenses: Decimal
    let range: DateRangeWindow
    let isPrivacyMasked: Bool
    @Binding var selectedCategoryID: String?

    @State private var chartAngleSelection: Double?
    @State private var selectionHapticTrigger = 0

    private struct CumulativeSlice {
        let item: CategoryBreakdownItem
        let lowerBound: Double
        let upperBound: Double
    }

    private var selectedCategory: CategoryBreakdownItem? {
        guard !isPrivacyMasked, let selectedCategoryID else { return nil }
        return categories.first { $0.id == selectedCategoryID }
    }

    private var cumulativeSlices: [CumulativeSlice] {
        var cursor: Double = 0
        return categories.compactMap { item in
            let val = max(0, NSDecimalNumber(decimal: item.totalSpent).doubleValue)
            guard val > 0 else { return nil }
            let slice = CumulativeSlice(item: item, lowerBound: cursor, upperBound: cursor + val)
            cursor += val
            return slice
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            headerRow

            if isPrivacyMasked {
                maskedRingPlaceholder
            } else if categories.isEmpty || totalExpenses <= .zero {
                emptyRingState
            } else {
                ringAndCenterOverlay
                categoryBreakdownRows
            }
        }
        .sensoryFeedback(.selection, trigger: selectionHapticTrigger) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
        .onChange(of: categories.map(\.id)) { _, newIDs in
            if let currentID = selectedCategoryID, !newIDs.contains(currentID) {
                selectedCategoryID = nil
            }
        }
    }

    // MARK: - Header

    private var headerRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Where it went")
                    .font(AppTheme.Typography.editorialDisplay)
                    .foregroundStyle(AppTheme.textPrimary)

                if let selected = selectedCategory {
                    let txWord = selected.transactionCount == 1 ? "expense" : "expenses"
                    Text("\(selected.name) · \(selected.transactionCount) \(txWord)")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.brandEmerald)
                } else if !isPrivacyMasked && !categories.isEmpty {
                    Text("\(categories.count) \(categories.count == 1 ? "category" : "categories") · Tap segment to inspect")
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }

            Spacer(minLength: 8)

            if selectedCategory != nil {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        selectedCategoryID = nil
                    }
                    selectionHapticTrigger += 1
                } label: {
                    Label("Reset", systemImage: "arrow.counterclockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 34)
                        .background(Capsule().fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.10)))
                }
                .buttonStyle(TactileButtonStyle())
                .frame(minHeight: 44)
                .accessibilityLabel("Reset category selection")
            }
        }
    }

    // MARK: - Interactive SectorMark Ring

    private var ringAndCenterOverlay: some View {
        let singleCategory = cumulativeSlices.count <= 1
        let angularGap: CGFloat = singleCategory ? 0 : 2.2

        return ZStack {
            Chart(cumulativeSlices, id: \.item.id) { slice in
                let item = slice.item
                let tint = AppTheme.accessibleCategoryTint(hex: item.colorHex, colorScheme: colorScheme)
                let isSelected = selectedCategoryID == item.id
                let isDimmed = selectedCategoryID != nil && !isSelected

                SectorMark(
                    angle: .value("Amount", NSDecimalNumber(decimal: item.totalSpent).doubleValue),
                    innerRadius: .ratio(0.66),
                    outerRadius: .ratio(isSelected ? 1.0 : 0.93),
                    angularInset: angularGap
                )
                .cornerRadius(singleCategory ? 0 : 4.5)
                .foregroundStyle(tint.opacity(isDimmed ? 0.24 : 0.94))
            }
            .chartLegend(.hidden)
            .chartAngleSelection(value: $chartAngleSelection)
            .frame(height: dynamicTypeSize.isAccessibilitySize ? 220 : 244)
            .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: selectedCategoryID)
            .animation(AppMotion.smooth(reduceMotion, duration: 0.28), value: totalExpenses)
            .onChange(of: chartAngleSelection) { _, newValue in
                guard let angleValue = newValue else { return }
                if let matched = cumulativeSlices.first(where: { angleValue >= $0.lowerBound && angleValue <= $0.upperBound }) {
                    if selectedCategoryID != matched.item.id {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            selectedCategoryID = matched.item.id
                        }
                        selectionHapticTrigger += 1
                    }
                }
            }
            .accessibilityHidden(true)

            centerMetricView
        }
        .padding(.vertical, AppTheme.Spacing.xs)
    }

    private var centerMetricView: some View {
        let displayTitle = selectedCategory?.name ?? "Total spent"
        let displayAmount = selectedCategory?.totalSpent ?? totalExpenses
        let displaySubtitle = selectedCategory.map {
            LedgerCalculator.formattedPercentage($0.percentageOfTotal) + " of period"
        } ?? range.title

        return VStack(spacing: 4) {
            Text(displayTitle)
                .font(AppTheme.Typography.caption.weight(.medium))
                .foregroundStyle(selectedCategory != nil ? AppTheme.brandEmerald : AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)

            AmountText(
                amount: displayAmount,
                colorOverride: AppTheme.textPrimary,
                font: AppTheme.Typography.primaryMetric
            )
            .lineLimit(1)
            .minimumScaleFactor(0.62)

            Text(displaySubtitle)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)

            if let selected = selectedCategory {
                NavigationLink {
                    CategoryTransactionsView(
                        categoryID: selected.categoryID,
                        categoryName: selected.name,
                        range: range
                    )
                } label: {
                    Label("Transactions", systemImage: "arrow.up.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.10)))
                }
                .padding(.top, 2)
                .accessibilityLabel("View transactions for \(selected.name)")
            }
        }
        .frame(maxWidth: 146)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            ReportsAnalyticsService.spendingRingAccessibilitySummary(
                selectedCategory: selectedCategory,
                totalExpenses: totalExpenses,
                categoryCount: categories.count,
                isPrivacyMasked: isPrivacyMasked
            )
        )
    }

    // MARK: - Interactive Category Rows & Drill-Down

    private var categoryBreakdownRows: some View {
        let maxDouble = max(NSDecimalNumber(decimal: totalExpenses).doubleValue, 1.0)

        return VStack(spacing: 2) {
            ForEach(categories) { item in
                let tint = AppTheme.accessibleCategoryTint(hex: item.colorHex, colorScheme: colorScheme)
                let isSelected = selectedCategoryID == item.id
                let isDimmed = selectedCategoryID != nil && !isSelected
                let fraction = min(max(NSDecimalNumber(decimal: item.totalSpent).doubleValue / maxDouble, 0.015), 1.0)

                HStack(spacing: AppTheme.Spacing.sm) {
                    Button {
                        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                            selectedCategoryID = isSelected ? nil : item.id
                        }
                        selectionHapticTrigger += 1
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: AppTheme.Spacing.sm) {
                                Circle()
                                    .fill(tint)
                                    .frame(width: 9, height: 9)
                                    .accessibilityHidden(true)

                                Text(item.name)
                                    .font(AppTheme.Typography.rowTitle)
                                    .foregroundStyle(AppTheme.textPrimary)
                                    .lineLimit(1)

                                Spacer(minLength: 8)

                                VStack(alignment: .trailing, spacing: 1) {
                                    AmountText(
                                        amount: item.totalSpent,
                                        colorOverride: AppTheme.textPrimary,
                                        font: .subheadline.weight(.semibold)
                                    )

                                    Text("\(LedgerCalculator.formattedPercentage(item.percentageOfTotal)) · \(item.transactionCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(AppTheme.secondarySurface.opacity(0.7))
                                    Capsule()
                                        .fill(tint)
                                        .frame(width: max(4, geo.size.width * fraction))
                                        .animation(AppMotion.smooth(reduceMotion), value: fraction)
                                }
                            }
                            .frame(height: 4)
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                .fill(isSelected ? AppTheme.surface : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                .strokeBorder(isSelected ? tint.opacity(0.6) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .opacity(isDimmed ? 0.52 : 1.0)
                    .accessibilityLabel("\(item.name), \(INRFormatter.string(from: item.totalSpent)), \(LedgerCalculator.formattedPercentage(item.percentageOfTotal)), \(item.transactionCount) expenses")
                    .accessibilityHint(isSelected ? "Selected. Double tap to clear selection." : "Double tap to highlight in ring.")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])

                    NavigationLink {
                        CategoryTransactionsView(
                            categoryID: item.categoryID,
                            categoryName: item.name,
                            range: range
                        )
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(AppTheme.textSecondary)
                            .frame(width: 44, height: 48)
                            .contentShape(Rectangle())
                    }
                    .opacity(isDimmed ? 0.55 : 1.0)
                    .accessibilityLabel("Open \(item.name) transactions")
                }

                if item.id != categories.last?.id {
                    Divider()
                        .overlay(AppTheme.separator.opacity(0.55))
                        .padding(.leading, 10)
                }
            }
        }
    }

    // MARK: - Empty & Privacy States

    private var emptyRingState: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
            Label("No personal expenses recorded", systemImage: "chart.pie")
                .font(AppTheme.Typography.rowTitle)
                .foregroundStyle(AppTheme.textPrimary)

            Text("Personal expenses in \(range.title) will organize into categories here.")
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, AppTheme.Spacing.lg)
    }

    private var maskedRingPlaceholder: some View {
        VStack(spacing: AppTheme.Spacing.md) {
            ZStack {
                Circle()
                    .strokeBorder(AppTheme.secondarySurface, lineWidth: 22)
                    .frame(width: 184, height: 184)

                VStack(spacing: 4) {
                    Image(systemName: "eye.slash")
                        .font(.title3)
                        .foregroundStyle(AppTheme.textSecondary)
                    Text("••••••")
                        .font(AppTheme.Typography.primaryMetric)
                        .foregroundStyle(AppTheme.textPrimary)
                    Text("Breakdown hidden")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
            .padding(.vertical, AppTheme.Spacing.sm)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Category spending breakdown hidden in Privacy Mode")
    }
}
