//
//  LockScreenQuickAddWidget.swift
//  PocketTrackWidgets
//
//  Lock Screen (`accessoryCircular`) launcher opening Quick Add by default,
//  or optionally Smart Add / Scan Receipt via native WidgetConfigurationIntent.
//

import AppIntents
import SwiftUI
import WidgetKit

enum LockScreenActionChoice: String, AppEnum, Sendable {
    case quickAdd
    case smartAdd
    case scanReceipt

    nonisolated static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Action"
    }

    nonisolated static var caseDisplayRepresentations: [LockScreenActionChoice: DisplayRepresentation] {
        [
            .quickAdd: "Quick Add",
            .smartAdd: "Smart Add",
            .scanReceipt: "Scan Receipt"
        ]
    }

    nonisolated var symbolName: String {
        switch self {
        case .quickAdd: return "plus.circle.fill"
        case .smartAdd: return "sparkles"
        case .scanReceipt: return "doc.viewfinder"
        }
    }

    nonisolated var label: String {
        switch self {
        case .quickAdd: return "Quick Add"
        case .smartAdd: return "Smart Add"
        case .scanReceipt: return "Scan Receipt"
        }
    }

    nonisolated var destinationURL: URL {
        switch self {
        case .quickAdd: return WidgetSharedConfiguration.quickAddURL
        case .smartAdd: return WidgetSharedConfiguration.smartAddURL
        case .scanReceipt: return WidgetSharedConfiguration.scanReceiptURL
        }
    }
}

struct LockScreenQuickActionIntent: WidgetConfigurationIntent {
    nonisolated static var title: LocalizedStringResource { "PocketTrack Action" }
    nonisolated static var description: IntentDescription {
        "Choose which PocketTrack entry screen opens when you tap this Lock Screen widget."
    }

    @Parameter(title: "Action", default: .quickAdd)
    var action: LockScreenActionChoice
}

nonisolated struct LockScreenQuickAddEntry: TimelineEntry {
    let date: Date
    let choice: LockScreenActionChoice
}

nonisolated struct LockScreenQuickAddProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> LockScreenQuickAddEntry {
        LockScreenQuickAddEntry(date: .now, choice: .quickAdd)
    }

    func snapshot(for configuration: LockScreenQuickActionIntent, in context: Context) async -> LockScreenQuickAddEntry {
        LockScreenQuickAddEntry(date: .now, choice: configuration.action)
    }

    func timeline(for configuration: LockScreenQuickActionIntent, in context: Context) async -> Timeline<LockScreenQuickAddEntry> {
        Timeline(entries: [LockScreenQuickAddEntry(date: .now, choice: configuration.action)], policy: .never)
    }
}

struct LockScreenQuickAddWidget: Widget {
    let kind: String = WidgetSharedConfiguration.WidgetKind.lockScreenQuickAdd

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: LockScreenQuickActionIntent.self,
            provider: LockScreenQuickAddProvider()
        ) { entry in
            LockScreenQuickAddWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color.clear
                }
        }
        .configurationDisplayName("Quick Entry")
        .description("Open Quick Add, Smart Add, or Receipt Scanner from your Lock Screen.")
        .supportedFamilies([.accessoryCircular])
    }
}

struct LockScreenQuickAddWidgetView: View {
    let entry: LockScreenQuickAddEntry

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            Image(systemName: entry.choice.symbolName)
                .font(.title3.weight(.semibold))
        }
        .widgetURL(entry.choice.destinationURL)
        .accessibilityLabel("Open PocketTrack \(entry.choice.label)")
    }
}
