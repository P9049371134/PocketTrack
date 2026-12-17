//
//  SettingsView.swift
//  PocketTrack
//
//  Organized Emerald Intelligence Settings covering appearance, ambient motion,
//  privacy masking, security, PocketTrack Intelligence, local models, categories,
//  budgets, notifications, backup/restore, data management, and quiet diagnostics.
//

import SwiftData
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.dark.rawValue
    @AppStorage("pockettrack_privacy_masked") private var isPrivacyMasked = false
    @AppStorage("pockettrack_last_backup_timestamp") private var lastBackupTimestamp: Double = 0
    @Query(sort: \Category.sortOrder) private var categories: [Category]

    @Bindable private var modelManager = LocalModelManager.shared
    @Bindable private var appearanceSettings = AppAppearanceSettings.shared
    @State private var viewModel = SettingsViewModel()
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined
    @State private var isDiagnosticsExpanded = false

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(rawValue: appAppearanceRaw) ?? .dark },
            set: { appAppearanceRaw = $0.rawValue }
        )
    }

    private var lastBackupLabel: String {
        guard lastBackupTimestamp > 0 else { return "No backup yet" }
        let date = Date(timeIntervalSince1970: lastBackupTimestamp)
        return date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
    }

    private var activeCategoryCount: Int {
        categories.filter { !$0.isArchived }.count
    }

    private var archivedCategoryCount: Int {
        categories.filter(\.isArchived).count
    }

    private var motionDiagnostics: AmbientMotionDiagnostics {
        AmbientMotionGate.diagnostics(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase
        )
    }

    var body: some View {
        List {
            appearanceAndMotionSection

            privacyAndSecuritySection

            intelligenceSection

            categoriesAndBudgetsSection

            backupAndDataSection

            advancedDiagnosticsSection

            aboutSection
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
        }
        .onChange(of: scenePhase) { _, newPhase in
            guard newPhase == .active else { return }
            Task {
                notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
            }
        }
    }

    // MARK: - Sections

    private var appearanceAndMotionSection: some View {
        Section {
            Picker("Theme", selection: appearanceBinding) {
                ForEach(AppAppearance.allCases) { appearance in
                    Text(appearance.displayName).tag(appearance)
                }
            }
            .pickerStyle(.segmented)

            NavigationLink {
                EmeraldMaterialPlaygroundView()
            } label: {
                LabeledContent {
                    Text(appearanceSettings.backdropStyle.rawValue)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } label: {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Appearance & Motion")
                            Text(motionStatusText)
                                .font(.caption)
                                .foregroundStyle(motionDiagnostics.effectiveShouldAnimate ? AppTheme.brandEmerald : AppTheme.textSecondary)
                        }
                    } icon: {
                        Image(systemName: "sparkles.rectangle.stack")
                            .foregroundStyle(AppTheme.brandEmerald)
                    }
                }
            }
        } header: {
            Text("Appearance & Motion")
        } footer: {
            Text("Dark-first by default with Warm Porcelain Light Mode. Customize atmospheric style, ambient motion intensity, and tactile haptics.")
        }
    }

    private var privacyAndSecuritySection: some View {
        Section {
            Toggle(isOn: $isPrivacyMasked) {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Privacy Masking")
                        Text("Hide amounts across Home, Reports, Activity, Friends & Budgets")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: isPrivacyMasked ? "eye.slash.fill" : "eye.fill")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }
            .tint(AppTheme.brandEmerald)

            NavigationLink {
                PrivacySecurityView()
            } label: {
                Label("App Lock & Passcode", systemImage: "lock.shield")
            }

            NavigationLink {
                WidgetSettingsView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Widgets & Lock Screen")
                        Text("App Group sharing & glance masking")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "square.grid.2x2.fill")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }
        } header: {
            Text("Privacy & Security")
        }
    }

    private var intelligenceSection: some View {
        Section {
            NavigationLink {
                AISettingsView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("PocketTrack Intelligence")
                        Text("On-device privacy, history & response preferences")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "sparkles")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }

            NavigationLink {
                AIModelSetupView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Local Models & Calibration")
                        Text(modelManager.activeModel?.displayName ?? "No offline model installed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "cpu.fill")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }
        } header: {
            Text("Intelligence")
        } footer: {
            Text("Supports offline Qwen3.5-2B and Qwen3-4B-Instruct-2507 models via llama.cpp. Voice Capture and AI dictation use on-device speech recognition only.")
        }
    }

    private var categoriesAndBudgetsSection: some View {
        Section {
            NavigationLink {
                CategoryManagerView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Categories")
                        Text(
                            archivedCategoryCount > 0
                                ? "\(activeCategoryCount) active · \(archivedCategoryCount) archived"
                                : "\(activeCategoryCount) active"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "square.grid.2x2")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }

            NavigationLink {
                BudgetView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Budgets & Daily Pace")
                        Text("Monthly spending caps & 80% / 100% alerts")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "chart.bar.doc.horizontal")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }

            HStack(spacing: AppTheme.Spacing.sm) {
                Label("Budget Notifications", systemImage: notificationIconName)
                    .foregroundStyle(AppTheme.textPrimary)

                Spacer()

                if notificationStatus == .notDetermined {
                    Button("Enable") {
                        Task {
                            _ = await LocalBudgetNotificationScheduler.shared.requestAuthorization()
                            notificationStatus = await LocalBudgetNotificationScheduler.shared.authorizationStatus()
                        }
                    }
                    .font(.caption.weight(.semibold))
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                } else {
                    Text(notificationStatusLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(notificationStatusColor)
                }
            }
        } header: {
            Text("Categories, Budgets & Alerts")
        }
    }

    private var backupAndDataSection: some View {
        Section {
            NavigationLink {
                BackupRestoreView()
            } label: {
                Label {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Backup, Restore & CSV Export")
                        Text("Last backup: \(lastBackupLabel)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "externaldrive.badge.checkmark")
                        .foregroundStyle(AppTheme.brandEmerald)
                }
            }

            LabeledContent {
                Text("INR (₹)")
                    .foregroundStyle(.secondary)
            } label: {
                Label("Currency", systemImage: "indianrupeesign.circle")
            }

            LabeledContent {
                Text("1,23,456.78")
                    .foregroundStyle(.secondary)
            } label: {
                Label("Number Format", systemImage: "textformat.123")
            }

            LabeledContent {
                Text("On-Device Only")
                    .foregroundStyle(.secondary)
            } label: {
                Label("Storage Mode", systemImage: "internaldrive")
            }
        } header: {
            Text("Backup, Currency & Data")
        }
    }

    private var advancedDiagnosticsSection: some View {
        Section {
            DisclosureGroup("Advanced Diagnostics", isExpanded: $isDiagnosticsExpanded) {
                NavigationLink {
                    AIModelDiagnosticsView()
                } label: {
                    Label("AI Runtime & Memory Telemetry", systemImage: "waveform.path.ecg")
                }
            }
        } footer: {
            Text("Developer & performance diagnostics kept tucked away from everyday controls.")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent {
                Text("PocketTrack")
                    .foregroundStyle(.secondary)
            } label: {
                Label("Application", systemImage: "wallet.bifold")
            }

            LabeledContent {
                Text("Emerald Intelligence")
                    .foregroundStyle(AppTheme.brandEmerald)
            } label: {
                Label("Edition", systemImage: "sparkles")
            }

            LabeledContent {
                Text(viewModel.appVersion)
                    .foregroundStyle(.secondary)
            } label: {
                Label("Version", systemImage: "info.circle")
            }
        } header: {
            Text("About")
        }
    }

    // MARK: - Helpers

    private var motionStatusText: String {
        switch motionDiagnostics.quality {
        case .full:
            return "\(appearanceSettings.motionIntensity.displayName) · Active"
        case .balanced:
            return "\(appearanceSettings.motionIntensity.displayName) · Balanced"
        case .lightweight:
            return "\(appearanceSettings.motionIntensity.displayName) · Lightweight"
        case .staticFallback:
            return "Paused"
        }
    }

    private var notificationIconName: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return "bell.badge.fill"
        case .denied: return "bell.slash"
        case .notDetermined: return "bell"
        @unknown default: return "bell"
        }
    }

    private var notificationStatusLabel: String {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return "Allowed"
        case .denied: return "Off in iOS Settings"
        case .notDetermined: return "Not Set"
        @unknown default: return "Unknown"
        }
    }

    private var notificationStatusColor: Color {
        switch notificationStatus {
        case .authorized, .provisional, .ephemeral: return AppTheme.brandEmerald
        case .denied: return AppTheme.warning
        case .notDetermined: return AppTheme.textSecondary
        @unknown default: return AppTheme.textSecondary
        }
    }
}

#Preview {
    NavigationStack {
        SettingsView()
    }
}
