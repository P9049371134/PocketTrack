//
//  AIChartView.swift
//  PocketTrack
//
//  Interactive offline Swift Charts renderer backed strictly by verified AIChartSpec
//  data. Supports Bar, Donut, Line/Area, Comparison, and Forecast confidence bands.
//

import Charts
import SwiftUI

struct AIChartView: View {
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    let spec: AIChartSpec

    @State private var selectedLabel: String?
    @State private var isExpandedPresented = false

    var body: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(spec.title)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(spec.dataClassification.displayBadge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(spec.dataClassification == .projectedForecast ? AppTheme.warning : AppTheme.brandEmerald)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    Capsule().fill(
                                        (spec.dataClassification == .projectedForecast ? AppTheme.warning : AppTheme.brandEmerald).opacity(0.12)
                                    )
                                )
                        }
                        Text(spec.subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if !spec.points.isEmpty && !isPrivacyMasked {
                        Button {
                            isExpandedPresented = true
                        } label: {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption.weight(.semibold))
                                .padding(6)
                                .background(Circle().fill(AppTheme.controlBackground))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Expand chart \(spec.title)")
                    }
                }

                if let selectedLabel, !isPrivacyMasked, let matchingPoint = selectedPoints(for: selectedLabel).first {
                    selectedCallout(for: selectedLabel, points: selectedPoints(for: selectedLabel), first: matchingPoint)
                }

                if isPrivacyMasked {
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .fill(AppTheme.controlBackground)
                        .frame(height: 120)
                        .overlay {
                            Label("Chart hidden in Privacy Mode", systemImage: "eye.slash")
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("Financial chart hidden in Privacy Mode")
                } else if spec.points.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "chart.bar.xaxis")
                            .foregroundStyle(.secondary)
                        Text(spec.emptyReason ?? "No matching records to chart.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 90)
                } else {
                    chartBody(height: 190)
                }
            }
        }
        .sheet(isPresented: $isExpandedPresented) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(spec.title)
                                .font(.title3.weight(.bold))
                            Text(spec.subtitle)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        if isPrivacyMasked {
                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                .fill(AppTheme.controlBackground)
                                .frame(height: 180)
                                .overlay {
                                    Label("Chart and values hidden in Privacy Mode", systemImage: "eye.slash")
                                        .font(AppTheme.Typography.caption)
                                        .foregroundStyle(AppTheme.textSecondary)
                                }
                                .accessibilityElement(children: .combine)
                                .accessibilityLabel("Financial chart and verified values hidden in Privacy Mode")
                        } else {
                            if let selectedLabel, let matchingPoint = selectedPoints(for: selectedLabel).first {
                                selectedCallout(for: selectedLabel, points: selectedPoints(for: selectedLabel), first: matchingPoint)
                            }
                            chartBody(height: 300)
                            dataTable
                        }
                    }
                    .padding()
                }
                .background(EmeraldFlowBackdrop())
                .navigationTitle("Chart Detail")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { isExpandedPresented = false }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func chartBody(height: CGFloat) -> some View {
        switch spec.kind {
        case .donut:
            donutChart(height: height)
        case .bar:
            barChart(height: height)
        case .comparison:
            comparisonChart(height: height)
        case .line, .area:
            trendChart(height: height, fillArea: spec.kind == .area)
        case .forecast:
            forecastChart(height: height)
        }
    }

    private func barChart(height: CGFloat) -> some View {
        Chart(spec.points) { pt in
            BarMark(
                x: .value("Category", pt.label),
                y: .value("Amount", pt.doubleValue)
            )
            .foregroundStyle(pt.colorHex.map { Color(hex: $0) } ?? AppTheme.brandEmerald)
            .cornerRadius(6)
        }
        .chartXSelection(value: $selectedLabel)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(shortINR(d)).font(.caption2)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func donutChart(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            Chart(spec.points) { pt in
                let isDimmed = selectedLabel != nil && selectedLabel != pt.label
                SectorMark(
                    angle: .value("Amount", pt.doubleValue),
                    innerRadius: .ratio(0.56),
                    angularInset: 1.5
                )
                .foregroundStyle(pt.colorHex.map { Color(hex: $0) } ?? AppTheme.brandEmerald)
                .opacity(isDimmed ? 0.35 : 1.0)
                .cornerRadius(4)
            }
            .frame(height: height)

            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                ForEach(spec.points) { pt in
                    Button {
                        selectedLabel = (selectedLabel == pt.label) ? nil : pt.label
                    } label: {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(pt.colorHex.map { Color(hex: $0) } ?? AppTheme.brandEmerald)
                                .frame(width: 8, height: 8)
                            Text(pt.label)
                                .font(.caption2.weight(selectedLabel == pt.label ? .bold : .regular))
                                .lineLimit(1)
                            Spacer(minLength: 2)
                            Text(INRFormatter.string(from: pt.value))
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(selectedLabel == pt.label ? AppTheme.brandEmerald.opacity(0.12) : Color.clear)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func comparisonChart(height: CGFloat) -> some View {
        Chart(spec.points) { pt in
            BarMark(
                x: .value("Item", pt.label),
                y: .value("Amount", pt.doubleValue)
            )
            .position(by: .value("Series", pt.series))
            .foregroundStyle(by: .value("Series", pt.series))
            .cornerRadius(4)
        }
        .chartForegroundStyleScale([
            "Income": AppTheme.positive,
            "Expenses": AppTheme.negative,
            "Spent": AppTheme.negative,
            "Limit": AppTheme.brandNavy,
            "Required/mo": AppTheme.brandNavy,
            "Post-Goal Surplus": AppTheme.positive
        ])
        .chartXSelection(value: $selectedLabel)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(shortINR(d)).font(.caption2)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func trendChart(height: CGFloat, fillArea: Bool) -> some View {
        Chart(spec.points) { pt in
            if fillArea {
                AreaMark(
                    x: .value("Month", pt.label),
                    y: .value("Amount", pt.doubleValue)
                )
                .foregroundStyle(by: .value("Series", pt.series))
                .opacity(0.18)
            }
            LineMark(
                x: .value("Month", pt.label),
                y: .value("Amount", pt.doubleValue)
            )
            .foregroundStyle(by: .value("Series", pt.series))
            .symbol(Circle())
            .lineStyle(StrokeStyle(lineWidth: 2))
        }
        .chartForegroundStyleScale([
            "Income": AppTheme.positive,
            "Expenses": AppTheme.negative
        ])
        .chartXSelection(value: $selectedLabel)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(shortINR(d)).font(.caption2)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private func forecastChart(height: CGFloat) -> some View {
        Chart(spec.points) { pt in
            if pt.isProjected, let lo = pt.lowerDouble, let hi = pt.upperDouble {
                AreaMark(
                    x: .value("Month", pt.label),
                    yStart: .value("Conservative", lo),
                    yEnd: .value("Higher", hi)
                )
                .foregroundStyle(AppTheme.brandEmerald.opacity(0.16))
            }
            LineMark(
                x: .value("Month", pt.label),
                y: .value("Expense", pt.doubleValue)
            )
            .foregroundStyle(by: .value("Series", pt.series))
            .lineStyle(StrokeStyle(lineWidth: 2.2, dash: pt.isProjected ? [5, 4] : []))
            .symbol(Circle())
        }
        .chartForegroundStyleScale([
            "Actual": AppTheme.brandNavy,
            "Projected": AppTheme.brandEmerald
        ])
        .chartXSelection(value: $selectedLabel)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine()
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(shortINR(d)).font(.caption2)
                    }
                }
            }
        }
        .frame(height: height)
    }

    private var dataTable: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Verified Values")
                .font(.subheadline.weight(.semibold))
            ForEach(spec.points) { pt in
                HStack {
                    Text(pt.series == "Amount" || pt.series == "Spent" ? pt.label : "\(pt.label) (\(pt.series))")
                        .font(.caption)
                    Spacer()
                    if let lo = pt.lowerBound, let hi = pt.upperBound {
                        Text("\(INRFormatter.string(from: lo)) – \(INRFormatter.string(from: hi))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Text(INRFormatter.string(from: pt.value))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                }
                Divider()
            }
        }
        .padding()
        .background(RoundedRectangle(cornerRadius: AppTheme.Radius.card, style: .continuous).fill(AppTheme.cardBackground))
    }

    private func selectedPoints(for label: String) -> [AIChartPoint] {
        spec.points.filter { $0.label == label }
    }

    private func selectedCallout(for label: String, points: [AIChartPoint], first: AIChartPoint) -> some View {
        HStack {
            Text(label)
                .font(.caption.weight(.semibold))
            Spacer()
            Text(points.map { "\($0.series): \(INRFormatter.string(from: $0.value))" }.joined(separator: " • "))
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.brandEmerald)
                .monospacedDigit()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(AppTheme.brandEmerald.opacity(0.10)))
    }

    private func shortINR(_ value: Double) -> String {
        if value >= 100_000 {
            return String(format: "₹%.1fL", value / 100_000)
        } else if value >= 1000 {
            return String(format: "₹%.1fk", value / 1000)
        }
        return String(format: "₹%.0f", value)
    }
}
