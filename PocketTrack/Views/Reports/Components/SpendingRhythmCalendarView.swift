//
//  SpendingRhythmCalendarView.swift
//  PocketTrack
//
//  Signature PocketTrack Spending Rhythm monthly calendar heatmap:
//  - Proper locale-aligned 7-column grid with rounded emerald intensity tiles
//  - Distinct Completed, Today (in-progress), Future, and Selected day treatments
//  - Daily Average, Highest Day, Completed No-Spend Days KPIs
//  - Selected day exact spend + matching transaction drill-down
//  - Weekday vs Weekend daily rhythm analysis
//  - Accessible Dynamic Type list mode & full Privacy Mode protection
//

import SwiftUI

struct SpendingRhythmCalendarView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    let snapshot: SpendingRhythmMonthSnapshot
    let isPrivacyMasked: Bool
    let onPreviousMonth: () -> Void
    let onNextMonth: () -> Void
    let canMoveNextMonth: Bool

    @State private var selectedDayID: Date?
    @State private var selectedTransactionForEdit: Transaction?
    @State private var selectionHapticTrigger = 0

    private var selectedCell: SpendingRhythmDayCell? {
        if let selectedDayID,
           let matched = snapshot.days.first(where: { $0.id == selectedDayID }) {
            return matched
        }
        if snapshot.isCurrentMonth {
            return snapshot.days.first { $0.temporalState == .todayInProgress }
        }
        return snapshot.highestSpendingDay ?? snapshot.days.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
            headerSection

            summaryMetricsRow

            if dynamicTypeSize.isAccessibilitySize {
                accessibleWeeksList
            } else {
                calendarHeatmapGrid
            }

            intensityLegendRow

            if let selected = selectedCell {
                selectedDayDetailSection(selected)
            }

            if snapshot.weekdayVsWeekend.hasSufficientData && !isPrivacyMasked {
                Divider()
                    .overlay(AppTheme.separator.opacity(0.6))
                weekdayWeekendSection
            }
        }
        .sensoryFeedback(.selection, trigger: selectionHapticTrigger) { _, _ in
            AppAppearanceSettings.shared.hapticsEnabled
        }
        .onChange(of: snapshot.monthStart) { _, _ in
            if snapshot.isCurrentMonth {
                selectedDayID = snapshot.days.first { $0.temporalState == .todayInProgress }?.id
            } else {
                selectedDayID = snapshot.highestSpendingDay?.id ?? snapshot.days.first?.id
            }
        }
        .sheet(item: $selectedTransactionForEdit) { transaction in
            TransactionFormView(transaction: transaction)
        }
    }

    // MARK: - Header & Month Navigation

    private var headerSection: some View {
        HStack(alignment: .center, spacing: AppTheme.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Spending Rhythm")
                    .font(AppTheme.Typography.editorialDisplay)
                    .foregroundStyle(AppTheme.textPrimary)

                Text(snapshot.monthTitle)
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            Spacer(minLength: 8)

            HStack(spacing: 4) {
                Button {
                    performMotion(reduceMotion, animation: AppMotion.smooth(reduceMotion)) {
                        onPreviousMonth()
                    }
                    selectionHapticTrigger += 1
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(AppTheme.secondarySurface.opacity(0.7)))
                }
                .buttonStyle(TactileButtonStyle())
                .accessibilityLabel("Previous month in Spending Rhythm")

                Button {
                    performMotion(reduceMotion, animation: AppMotion.smooth(reduceMotion)) {
                        onNextMonth()
                    }
                    selectionHapticTrigger += 1
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(canMoveNextMonth ? AppTheme.textPrimary : AppTheme.textTertiary)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(AppTheme.secondarySurface.opacity(canMoveNextMonth ? 0.7 : 0.35)))
                }
                .buttonStyle(TactileButtonStyle())
                .disabled(!canMoveNextMonth)
                .accessibilityLabel("Next month in Spending Rhythm")
            }
        }
    }

    // MARK: - KPI Strip

    private var summaryMetricsRow: some View {
        let cols: [GridItem] = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [
                GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                GridItem(.flexible(), spacing: AppTheme.Spacing.sm),
                GridItem(.flexible(), spacing: AppTheme.Spacing.sm)
            ]

        return LazyVGrid(columns: cols, alignment: .leading, spacing: AppTheme.Spacing.sm) {
            rhythmKPIBlock(
                label: "Daily average",
                value: isPrivacyMasked ? "••••" : INRFormatter.string(from: snapshot.averageDailySpend),
                detail: isPrivacyMasked
                    ? "Hidden"
                    : (snapshot.elapsedDayCount == 0
                        ? "Not started"
                        : "Over \(snapshot.elapsedDayCount) \(snapshot.elapsedDayCount == 1 ? "day" : "days")")
            )

            rhythmKPIBlock(
                label: "Highest day",
                value: {
                    if isPrivacyMasked { return "••••" }
                    guard let peak = snapshot.highestSpendingDay else { return "—" }
                    return INRFormatter.string(from: peak.totalSpent)
                }(),
                detail: {
                    if isPrivacyMasked { return "Hidden" }
                    guard let peak = snapshot.highestSpendingDay else { return "No spend yet" }
                    return peak.date.formatted(.dateTime.month(.abbreviated).day())
                }()
            )

            rhythmKPIBlock(
                label: "No-spend days",
                value: isPrivacyMasked ? "••" : "\(snapshot.noSpendCompletedDaysCount)",
                detail: isPrivacyMasked
                    ? "Hidden"
                    : (snapshot.completedDayCount == 0
                        ? "No completed days"
                        : "Of \(snapshot.completedDayCount) completed")
            )
        }
    }

    private func rhythmKPIBlock(label: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)

            Text(value)
                .font(.subheadline.weight(.bold).monospacedDigit())
                .foregroundStyle(AppTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .contentTransition(reduceMotion ? .identity : .numericText())

            Text(detail)
                .font(.caption2)
                .foregroundStyle(AppTheme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.6), lineWidth: 0.6)
        )
        .accessibilityElement(children: .combine)
    }

    // MARK: - 7-Column Signature Calendar Grid

    private var calendarHeatmapGrid: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                ForEach(Array(snapshot.weekdayHeaders.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(AppTheme.textSecondary)
                        .frame(maxWidth: .infinity)
                }
            }
            .accessibilityHidden(true)

            VStack(spacing: 6) {
                ForEach(snapshot.weeks) { week in
                    HStack(spacing: 6) {
                        ForEach(0..<7, id: \.self) { index in
                            if let cell = week.cells[index] {
                                dayTileButton(cell)
                            } else {
                                Color.clear
                                    .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 48)
                                    .accessibilityHidden(true)
                            }
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .fill(AppTheme.surface.opacity(colorScheme == .dark ? 0.92 : 1.0))
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.6)
        )
    }

    private func dayTileButton(_ cell: SpendingRhythmDayCell) -> some View {
        let isSelected = selectedCell?.id == cell.id
        let effectiveLevel = isPrivacyMasked ? 0 : cell.intensityLevel

        return Button {
            performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.2)) {
                selectedDayID = cell.id
            }
            selectionHapticTrigger += 1
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(tileBackground(level: effectiveLevel, state: cell.temporalState))

                if cell.temporalState == .future {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            AppTheme.separator.opacity(colorScheme == .dark ? 0.65 : 0.9),
                            style: StrokeStyle(lineWidth: 0.75, dash: [2.5, 2.5])
                        )
                } else if cell.temporalState == .todayInProgress && !isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(AppTheme.brandEmerald.opacity(0.75), lineWidth: 1.15)
                }

                if isSelected {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(AppTheme.brandEmerald, lineWidth: 2)
                }

                VStack(spacing: 2) {
                    Text("\(cell.dayNumber)")
                        .font(.caption.weight(isSelected || cell.temporalState == .todayInProgress ? .bold : .medium).monospacedDigit())
                        .foregroundStyle(tileTextColor(level: effectiveLevel, state: cell.temporalState))

                    if cell.temporalState == .todayInProgress {
                        Circle()
                            .fill(tileAccentDotColor(level: effectiveLevel, state: .todayInProgress))
                            .frame(width: 4, height: 4)
                    } else if cell.isNoSpendCompletedDay && !isPrivacyMasked {
                        Circle()
                            .strokeBorder(AppTheme.brandEmerald.opacity(0.55), lineWidth: 0.9)
                            .frame(width: 4.5, height: 4.5)
                    } else if !isPrivacyMasked && cell.totalSpent > .zero && cell.temporalState != .future {
                        Circle()
                            .fill(tileAccentDotColor(level: effectiveLevel, state: cell.temporalState))
                            .frame(width: 4, height: 4)
                    } else {
                        Color.clear.frame(width: 4, height: 4)
                    }
                }
            }
            .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 48)
            .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel(for: cell))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Accessible List Mode for Large Dynamic Type

    private var accessibleWeeksList: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ForEach(snapshot.days) { cell in
                let isSelected = selectedCell?.id == cell.id
                Button {
                    performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                        selectedDayID = cell.id
                    }
                    selectionHapticTrigger += 1
                } label: {
                    HStack(spacing: AppTheme.Spacing.sm) {
                        Text(cell.date.formatted(.dateTime.weekday(.abbreviated).day()))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(cell.temporalState == .future ? AppTheme.textTertiary : AppTheme.textPrimary)

                        if cell.temporalState == .todayInProgress {
                            Text("Today")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(AppTheme.brandEmerald)
                        } else if cell.temporalState == .future {
                            Text("Future")
                                .font(.caption2)
                                .foregroundStyle(AppTheme.textTertiary)
                        }

                        Spacer()

                        Text(isPrivacyMasked ? "••••" : INRFormatter.string(from: cell.totalSpent))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(cell.totalSpent > .zero ? AppTheme.textPrimary : AppTheme.textSecondary)
                    }
                    .padding(.horizontal, AppTheme.Spacing.md)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .background(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                            .fill(isSelected ? AppTheme.atmosphericSurface : AppTheme.surface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                            .strokeBorder(isSelected ? AppTheme.brandEmerald : AppTheme.separator.opacity(0.6), lineWidth: isSelected ? 1.5 : 0.6)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(accessibilityLabel(for: cell))
            }
        }
    }

    // MARK: - Intensity Legend

    private var intensityLegendRow: some View {
        HStack(spacing: AppTheme.Spacing.sm) {
            HStack(spacing: 4) {
                Circle()
                    .strokeBorder(AppTheme.brandEmerald.opacity(0.6), lineWidth: 1)
                    .frame(width: 7, height: 7)
                Text("No spend (completed)")
                    .font(.caption2)
                    .foregroundStyle(AppTheme.textSecondary)
            }

            Spacer(minLength: 4)

            if !isPrivacyMasked {
                HStack(spacing: 4) {
                    Text("Low")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)

                    ForEach(0...4, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(tileBackground(level: level, state: .completedPast))
                            .frame(width: 12, height: 12)
                            .overlay(
                                RoundedRectangle(cornerRadius: 3, style: .continuous)
                                    .strokeBorder(AppTheme.separator.opacity(0.4), lineWidth: 0.4)
                            )
                    }

                    Text("Peak")
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Intensity scale from no spend to peak spending day")
            }
        }
    }

    // MARK: - Selected Day Inspector & Matching Transactions

    private func selectedDayDetailSection(_ cell: SpendingRhythmDayCell) -> some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            HStack(alignment: .firstTextBaseline, spacing: AppTheme.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(cell.date.formatted(.dateTime.weekday(.wide).month(.abbreviated).day()))
                        .font(AppTheme.Typography.rowTitle)
                        .foregroundStyle(AppTheme.textPrimary)

                    Text(temporalStatusLabel(for: cell))
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(cell.temporalState == .todayInProgress ? AppTheme.brandEmerald : AppTheme.textSecondary)
                }

                Spacer()

                if isPrivacyMasked {
                    Text("••••")
                        .font(AppTheme.Typography.primaryMetric)
                        .foregroundStyle(AppTheme.textSecondary)
                } else {
                    AmountText(
                        amount: cell.totalSpent,
                        colorOverride: AppTheme.textPrimary,
                        font: AppTheme.Typography.primaryMetric
                    )
                }
            }

            if isPrivacyMasked {
                Text("Daily transactions are concealed while Privacy Mode is active.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            } else if cell.transactions.isEmpty {
                Text(
                    cell.temporalState == .future
                        ? "Future date — excluded from no-spend day metrics."
                        : (cell.temporalState == .todayInProgress
                            ? "No expenses logged so far today."
                            : "No personal expenses recorded on this day.")
                )
                .font(AppTheme.Typography.caption)
                .foregroundStyle(AppTheme.textSecondary)
            } else {
                Divider()
                    .overlay(AppTheme.separator.opacity(0.5))

                VStack(spacing: 0) {
                    ForEach(cell.transactions) { transaction in
                        Button {
                            selectedTransactionForEdit = transaction
                        } label: {
                            TransactionRowView(
                                transaction: transaction,
                                isPrivacyMasked: isPrivacyMasked
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if transaction.id != cell.transactions.last?.id {
                            Divider()
                                .overlay(AppTheme.separator.opacity(0.45))
                                .padding(.leading, 48)
                        }
                    }
                }
            }
        }
        .padding(AppTheme.Spacing.md)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .fill(AppTheme.surface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.6)
        )
    }

    // MARK: - Weekday vs Weekend Comparison

    private var weekdayWeekendSection: some View {
        let comparison = snapshot.weekdayVsWeekend
        let maxAvg = max(
            NSDecimalNumber(decimal: max(comparison.weekdayDailyAverage, comparison.weekendDailyAverage)).doubleValue,
            1.0
        )
        let weekdayFraction = min(max(NSDecimalNumber(decimal: comparison.weekdayDailyAverage).doubleValue / maxAvg, 0.04), 1.0)
        let weekendFraction = min(max(NSDecimalNumber(decimal: comparison.weekendDailyAverage).doubleValue / maxAvg, 0.04), 1.0)

        return VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            Text("Weekday vs. Weekend pace")
                .font(AppTheme.Typography.caption.weight(.semibold))
                .foregroundStyle(AppTheme.textSecondary)

            rhythmPaceRow(
                label: "Weekdays",
                dailyAverage: comparison.weekdayDailyAverage,
                total: comparison.weekdayTotal,
                fraction: weekdayFraction,
                tint: colorScheme == .dark ? Color(hex: "#64748B") : Color(hex: "#788591")
            )

            rhythmPaceRow(
                label: "Weekends",
                dailyAverage: comparison.weekendDailyAverage,
                total: comparison.weekendTotal,
                fraction: weekendFraction,
                tint: AppTheme.brandEmerald
            )
        }
    }

    private func rhythmPaceRow(
        label: String,
        dailyAverage: Decimal,
        total: Decimal,
        fraction: Double,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppTheme.textPrimary)

                Spacer()

                Text("\(INRFormatter.string(from: dailyAverage))/day · \(INRFormatter.string(from: total)) total")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(AppTheme.textSecondary)
            }

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(AppTheme.secondarySurface.opacity(0.7))
                    Capsule()
                        .fill(tint)
                        .frame(width: max(6, geo.size.width * fraction))
                        .animation(AppMotion.smooth(reduceMotion), value: fraction)
                }
            }
            .frame(height: 5)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - Appearance & Accessibility Helpers

    private func tileBackground(level: Int, state: SpendingDayTemporalState) -> Color {
        if state == .future {
            return colorScheme == .dark
                ? AppTheme.secondarySurface.opacity(0.22)
                : AppTheme.secondarySurface.opacity(0.35)
        }
        switch level {
        case 1:
            return AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.16 : 0.14)
        case 2:
            return AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.34 : 0.30)
        case 3:
            return AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.62 : 0.56)
        case 4:
            return AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.90 : 0.88)
        default:
            return colorScheme == .dark
                ? AppTheme.secondarySurface.opacity(0.65)
                : AppTheme.secondarySurface.opacity(0.75)
        }
    }

    private func tileTextColor(level: Int, state: SpendingDayTemporalState) -> Color {
        if state == .future {
            return AppTheme.textTertiary
        }
        if level >= 3 {
            return AppTheme.onBrandEmerald
        }
        return AppTheme.textPrimary
    }

    private func tileAccentDotColor(level: Int, state: SpendingDayTemporalState) -> Color {
        if level >= 3 {
            return AppTheme.onBrandEmerald.opacity(0.92)
        }
        if state == .todayInProgress {
            return AppTheme.brandEmerald
        }
        return AppTheme.brandEmerald.opacity(0.85)
    }

    private func temporalStatusLabel(for cell: SpendingRhythmDayCell) -> String {
        switch cell.temporalState {
        case .completedPast:
            if cell.transactionCount == 0 {
                return "Completed day · No spend"
            }
            let word = cell.transactionCount == 1 ? "expense" : "expenses"
            return "Completed day · \(cell.transactionCount) \(word)"
        case .todayInProgress:
            if cell.transactionCount == 0 {
                return "Today · In progress"
            }
            let word = cell.transactionCount == 1 ? "expense" : "expenses"
            return "Today (in progress) · \(cell.transactionCount) \(word)"
        case .future:
            return "Upcoming date"
        }
    }

    private func accessibilityLabel(for cell: SpendingRhythmDayCell) -> String {
        cell.accessibilitySummary(isPrivacyMasked: isPrivacyMasked)
    }
}
