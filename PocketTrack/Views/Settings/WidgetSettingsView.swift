//
//  WidgetSettingsView.swift
//  PocketTrack
//
//  Configures Home Screen / Lock Screen widget privacy masking, shared snapshot
//  toggles, manual refresh, and App Group capability diagnostics.
//

import SwiftData
import SwiftUI

struct WidgetSettingsView: View {
    @Environment(\.modelContext) private var modelContext

    @State private var preferences: WidgetPrivacyPreferences = WidgetSnapshotStore.shared.loadPrivacyPreferences()
    @State private var snapshotStatus: WidgetSnapshotLoadResult = WidgetSnapshotStore.shared.loadSnapshot()
    @State private var didJustRefresh = false

    private var appGroupAvailable: Bool {
        WidgetSnapshotService.isAppGroupAvailable
    }

    private var lastUpdatedLabel: String {
        switch snapshotStatus {
        case .loaded(let snapshot):
            return snapshot.updatedAt.formatted(.dateTime.day().month(.abbreviated).hour().minute())
        case .sharingDisabled:
            return "Sharing disabled"
        case .appGroupUnavailable:
            return "App Group unavailable"
        case .missingSnapshot:
            return "Not synced yet"
        case .unsupportedVersion:
            return "Update required"
        case .corrupted:
            return "Needs refresh"
        }
    }

    var body: some View {
        Form {
            Section {
                HStack {
                    Label("Shared App Group", systemImage: appGroupAvailable ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                        .foregroundStyle(appGroupAvailable ? AppTheme.brandEmerald : AppTheme.warning)
                    Spacer()
                    Text(appGroupAvailable ? "Connected" : "Unavailable")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(appGroupAvailable ? AppTheme.brandEmerald : AppTheme.warning)
                }

                LabeledContent {
                    Text(lastUpdatedLabel)
                        .foregroundStyle(.secondary)
                } label: {
                    Label("Last Snapshot Sync", systemImage: "arrow.trianglehead.2.clockwise")
                }

                if !appGroupAvailable {
                    InlineNoticeView(
                        message: "Shared financial summary widgets require the App Groups capability (paid Apple Developer Program team). Quick Actions widgets remain usable without App Groups.",
                        tone: .warning
                    )
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                }
            } header: {
                Text("Status")
            }

            Section {
                Toggle("Share Financial Summaries", isOn: sharingEnabledBinding)

                Toggle("Show Amounts on Home Screen", isOn: homeAmountsBinding)
                    .disabled(!preferences.isFinancialSharingEnabled)

                Toggle("Show Amounts on Lock Screen", isOn: lockAmountsBinding)
                    .disabled(!preferences.isFinancialSharingEnabled)
            } header: {
                Text("Privacy Controls")
            } footer: {
                if !preferences.isFinancialSharingEnabled {
                    Text("Shared financial snapshot data has been removed. Quick Action widgets keep working; system-cached Home or Lock Screen widgets may take a moment to clear.")
                } else {
                    Text("Lock Screen amounts are hidden by default (₹••••). Visual masking limits glance exposure on the screen and does not encrypt widget previews.")
                }
            }

            Section {
                Button {
                    _ = WidgetSnapshotService.publishSnapshotNow(
                        in: modelContext,
                        forceReload: true
                    )
                    snapshotStatus = WidgetSnapshotStore.shared.loadSnapshot()
                    didJustRefresh = true
                } label: {
                    HStack {
                        Label("Refresh Widget Data", systemImage: "arrow.clockwise")
                        Spacer()
                        if didJustRefresh {
                            Text("Updated")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(AppTheme.brandEmerald)
                        }
                    }
                }
                .disabled(!preferences.isFinancialSharingEnabled)
            } header: {
                Text("Synchronization")
            } footer: {
                Text("Only aggregated daily/monthly personal totals and overall budget metrics are written—friend names, notes, receipt photos, and bank details are never shared.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Widgets & Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            preferences = WidgetSnapshotStore.shared.loadPrivacyPreferences()
            snapshotStatus = WidgetSnapshotStore.shared.loadSnapshot()
        }
    }

    private var sharingEnabledBinding: Binding<Bool> {
        Binding(
            get: { preferences.isFinancialSharingEnabled },
            set: { newValue in
                preferences.isFinancialSharingEnabled = newValue
                didJustRefresh = false
                WidgetSnapshotService.updatePrivacyPreferences(preferences, in: modelContext)
                snapshotStatus = WidgetSnapshotStore.shared.loadSnapshot()
            }
        )
    }

    private var homeAmountsBinding: Binding<Bool> {
        Binding(
            get: { preferences.showAmountsOnHomeScreen },
            set: { newValue in
                preferences.showAmountsOnHomeScreen = newValue
                didJustRefresh = false
                WidgetSnapshotService.updatePrivacyPreferences(preferences, in: modelContext)
                snapshotStatus = WidgetSnapshotStore.shared.loadSnapshot()
            }
        )
    }

    private var lockAmountsBinding: Binding<Bool> {
        Binding(
            get: { preferences.showAmountsOnLockScreen },
            set: { newValue in
                preferences.showAmountsOnLockScreen = newValue
                didJustRefresh = false
                WidgetSnapshotService.updatePrivacyPreferences(preferences, in: modelContext)
                snapshotStatus = WidgetSnapshotStore.shared.loadSnapshot()
            }
        )
    }
}

#Preview {
    NavigationStack {
        WidgetSettingsView()
    }
    .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
