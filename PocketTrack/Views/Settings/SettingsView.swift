//
//  SettingsView.swift
//  PocketTrack
//

import SwiftData
import SwiftUI

struct SettingsView: View {
    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.system.rawValue
    @AppStorage("pockettrack_last_backup_timestamp") private var lastBackupTimestamp: Double = 0
    @Query(sort: \Category.sortOrder) private var categories: [Category]
    @State private var viewModel = SettingsViewModel()

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(rawValue: appAppearanceRaw) ?? .system },
            set: { appAppearanceRaw = $0.rawValue }
        )
    }

    private var lastBackupLabel: String {
        guard lastBackupTimestamp > 0 else { return "Never" }
        return Date(timeIntervalSince1970: lastBackupTimestamp)
            .formatted(.dateTime.day().month(.abbreviated).year())
    }

    private var activeCategoryCount: Int {
        categories.filter { !$0.isArchived }.count
    }

    private var archivedCategoryCount: Int {
        categories.filter(\.isArchived).count
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Appearance") {
                    Picker("Theme", selection: appearanceBinding) {
                        ForEach(AppAppearance.allCases) { appearance in
                            Text(appearance.displayName).tag(appearance)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section("Categories") {
                    NavigationLink {
                        CategoryManagerView()
                    } label: {
                        LabeledContent {
                            Text(archivedCategoryCount > 0 ? "\(activeCategoryCount) active" : "\(activeCategoryCount)")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Manage Categories")
                                    Text("Customize income and expense categories")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "tag.fill")
                            }
                        }
                    }
                }

                Section("Backup & Restore") {
                    NavigationLink {
                        BackupRestoreView()
                    } label: {
                        LabeledContent {
                            Text(lastBackupLabel)
                                .foregroundStyle(.secondary)
                        } label: {
                            Label("Backup, Restore & CSV", systemImage: "externaldrive.badge.checkmark")
                        }
                    }
                }

                Section("Widgets & Privacy") {
                    NavigationLink {
                        PrivacySecurityView()
                    } label: {
                        LabeledContent {
                            Text(AppLockController.shared.isAppLockEnabled ? "On" : "Off")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("App Lock & Privacy")
                                    Text("Face ID, Passcode & App Switcher shield")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "lock.shield.fill")
                            }
                        }
                    }

                    NavigationLink {
                        WidgetSettingsView()
                    } label: {
                        LabeledContent {
                            Text(WidgetSnapshotStore.shared.loadPrivacyPreferences().isFinancialSharingEnabled ? "Active" : "Paused")
                                .foregroundStyle(.secondary)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Widget Privacy & Sync")
                                    Text("Control Home & Lock Screen amounts")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "apps.iphone")
                            }
                        }
                    }
                }

                Section("PocketTrack AI (Offline)") {
                    NavigationLink {
                        AISettingsView()
                    } label: {
                        LabeledContent {
                            Text(LocalModelManager.shared.activeModel?.displayName ?? "Setup")
                                .foregroundStyle(LocalModelManager.shared.activeModel == nil ? AppTheme.warning : .secondary)
                                .lineLimit(1)
                        } label: {
                            Label {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("AI Assistant & Privacy")
                                    Text("Manage local GGUF models & permissions")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "brain.head.profile")
                            }
                        }
                    }

                    NavigationLink {
                        AIModelSetupView()
                    } label: {
                        Label("Offline AI Models & Calibration", systemImage: "cpu.fill")
                    }
                }

                Section("Currency & Locale") {
                    LabeledContent {
                        Text(viewModel.currencyLabel)
                    } label: {
                        Label("Currency", systemImage: "indianrupeesign.circle")
                    }
                    LabeledContent {
                        Text("Indian (en_IN)")
                    } label: {
                        Label("Number Format", systemImage: "textformat.123")
                    }
                }

                Section("Data & Storage") {
                    LabeledContent {
                        Text(viewModel.storageDescription)
                    } label: {
                        Label("Storage Mode", systemImage: "internaldrive")
                    }
                    LabeledContent {
                        Text(archivedCategoryCount > 0 ? "\(activeCategoryCount) active, \(archivedCategoryCount) archived" : "\(activeCategoryCount)")
                    } label: {
                        Label("Categories", systemImage: "square.grid.2x2")
                    }
                }

                Section("About") {
                    LabeledContent {
                        Text("PocketTrack")
                    } label: {
                        Label("Application", systemImage: "wallet.bifold")
                    }
                    LabeledContent {
                        Text(viewModel.appVersion)
                    } label: {
                        Label("Version", systemImage: "info.circle")
                    }
                }
            }
            .background(AppTheme.screenBackground)
            .navigationTitle("Settings")
        }
    }
}

#Preview {
    SettingsView()
        .modelContainer(for: [Transaction.self, Category.self, Friend.self, FriendLedgerEntry.self, Budget.self], inMemory: true)
}
