//
//  QuickActionsWidget.swift
//  PocketTrackWidgets
//
//  Home Screen (`systemSmall`, `systemMedium`) launcher widget opening PocketTrack's
//  Quick Add, Smart Add, or Receipt Scanner directly without auto-saving or requiring App Groups.
//

import SwiftUI
import WidgetKit

nonisolated struct QuickActionsEntry: TimelineEntry {
    let date: Date
}

nonisolated struct QuickActionsTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickActionsEntry {
        QuickActionsEntry(date: .now)
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickActionsEntry) -> Void) {
        completion(QuickActionsEntry(date: .now))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickActionsEntry>) -> Void) {
        let entry = QuickActionsEntry(date: .now)
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct QuickActionsWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.quickActions

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: QuickActionsTimelineProvider()) { entry in
            QuickActionsWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(.systemBackground)
                }
        }
        .configurationDisplayName("Quick Actions")
        .description("Launch Quick Add, Smart Add, or Receipt Scanner straight from your Home Screen.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct QuickActionsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: QuickActionsEntry

    var body: some View {
        switch family {
        case .systemSmall:
            smallActionView
                .widgetURL(WidgetSharedConfiguration.quickAddURL)
        default:
            mediumActionsView
        }
    }

    private var smallActionView: some View {
        VStack(alignment: .leading, spacing: 8) {
            WidgetHeaderView(title: "PocketTrack")

            Spacer(minLength: 2)

            Image(systemName: "bolt.circle.fill")
                .font(.title.weight(.semibold))
                .foregroundStyle(WidgetTheme.brandEmerald)
                .widgetAccentable()

            Text("Quick Add")
                .font(.headline.weight(.bold))

            Text("Log expense, income, or friend split")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumActionsView: some View {
        VStack(alignment: .leading, spacing: 10) {
            WidgetHeaderView(title: "PocketTrack", badgeText: "Offline Entry")

            HStack(spacing: 10) {
                actionTile(
                    title: "Quick Add",
                    systemImage: "bolt.circle.fill",
                    destination: WidgetSharedConfiguration.quickAddURL,
                    tint: WidgetTheme.brandEmerald
                )

                actionTile(
                    title: "Smart Add",
                    systemImage: "sparkles",
                    destination: WidgetSharedConfiguration.smartAddURL,
                    tint: WidgetTheme.brandEmerald
                )

                actionTile(
                    title: "Scan Receipt",
                    systemImage: "doc.viewfinder",
                    destination: WidgetSharedConfiguration.scanReceiptURL,
                    tint: WidgetTheme.brandEmerald
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func actionTile(
        title: String,
        systemImage: String,
        destination: URL,
        tint: Color
    ) -> some View {
        Link(destination: destination) {
            VStack(spacing: 8) {
                Image(systemName: systemImage)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(tint)
                    .widgetAccentable()

                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(.secondarySystemFill))
            )
        }
    }
}

#Preview(as: .systemMedium) {
    QuickActionsWidget()
} timeline: {
    QuickActionsEntry(date: .now)
}
