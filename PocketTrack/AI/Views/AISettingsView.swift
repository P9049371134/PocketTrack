//
//  AISettingsView.swift
//  PocketTrack
//
//  Controls offline AI models, resource profiles, KV cache quantization precision,
//  financial access permissions, ephemeral chat defaults, and runtime diagnostics.
//

import SwiftUI

struct AISettingsView: View {
    @Bindable var modelManager = LocalModelManager.shared
    @Bindable var chatStorage = AIChatStorageService.shared

    @State private var isConfirmingDeleteAllChats = false
    @State private var isConfirmingDeleteAllPlans = false

    private var privacy: AIPrivacySettings { chatStorage.privacySettings }

    var body: some View {
        Form {
            Section("Active Offline Model") {
                NavigationLink {
                    AIModelSetupView()
                } label: {
                    LabeledContent {
                        Text(modelManager.activeModel?.displayName ?? "Not Installed")
                            .foregroundStyle(modelManager.activeModel == nil ? AppTheme.warning : .secondary)
                    } label: {
                        Label("Manage Local Models", systemImage: "cpu.fill")
                    }
                }

                Picker(
                    "Resource Profile",
                    selection: Binding(
                        get: { modelManager.resourceProfile },
                        set: { modelManager.setResourceProfile($0) }
                    )
                ) {
                    ForEach(AIResourceProfile.allCases) { profile in
                        Text(profile.displayName).tag(profile)
                    }
                }

                Text(modelManager.resourceProfile.subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if modelManager.resourceProfile.isExperimentalOptIn {
                    InlineNoticeView(
                        message: "Experimental 32K contexts are unverified on 6 GB devices and may be stepped down automatically if headroom is tight.",
                        tone: .warning
                    )
                }

                Picker(
                    "Attention Cache Precision",
                    selection: Binding(
                        get: { modelManager.preferredCachePrecision },
                        set: { modelManager.setPreferredCachePrecision($0) }
                    )
                ) {
                    ForEach(AIKVCachePrecision.allCases) { precision in
                        Text(precision.displayName).tag(precision)
                    }
                }

                Text("Q8_0 cuts KV cache RAM nearly in half compared to FP16 while preserving tool accuracy. Q4_0 saves more RAM but may fall back automatically if unsupported.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)

                Toggle(
                    "Prefer CPU Backend (Diagnostics)",
                    isOn: Binding(
                        get: { modelManager.preferCPUBackend },
                        set: { modelManager.setPreferCPUBackend($0) }
                    )
                )

                Text("Metal GPU is used by default when supported. Enable CPU-only strictly for diagnostic comparisons or thermal troubleshooting.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Allow Access to Financial Data", isOn: privacyBinding(\.allowFinancialDataAccess))
                Toggle("Allow Transaction & Budget Drafts", isOn: privacyBinding(\.allowDraftPreparation))
                    .disabled(!privacy.allowFinancialDataAccess)
                Toggle("Require App Lock for AI", isOn: privacyBinding(\.requireAppUnlockForAI))
                Toggle("Default Ephemeral Chats", isOn: privacyBinding(\.defaultEphemeralMode))
                Toggle("Save Conversation Summaries", isOn: privacyBinding(\.saveConversationSummaries))
                Toggle("Exclude AI Chats from iOS Backup", isOn: privacyBinding(\.excludeAIChatsFromCloudBackup))
                Toggle("Dismiss Keyboard on Send", isOn: privacyBinding(\.dismissKeyboardOnSend))
            } header: {
                Text("AI Privacy & Safety")
            } footer: {
                Text("AI tools always require explicit confirmation and live revalidation before saving transactions or budgets. Turning off financial access revokes cached context immediately.")
            }

            Section("Saved Memory & Goals") {
                LabeledContent("Saved Conversations", value: "\(chatStorage.conversations.count)")
                LabeledContent("Saved Financial Goals", value: "\(chatStorage.savedPlans.count)")

                Button("Delete All AI Conversations & Memory", role: .destructive) {
                    isConfirmingDeleteAllChats = true
                }
                .disabled(chatStorage.conversations.isEmpty)

                Button("Delete Saved Financial Goals", role: .destructive) {
                    isConfirmingDeleteAllPlans = true
                }
                .disabled(chatStorage.savedPlans.isEmpty)
            }

            Section("Hardware & Diagnostics") {
                NavigationLink {
                    AIModelDiagnosticsView()
                } label: {
                    Label("Runtime Memory & Calibration", systemImage: "gauge.with.dots.needle.33percent")
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("PocketTrack AI Settings")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete all AI conversations and summaries?", isPresented: $isConfirmingDeleteAllChats, titleVisibility: .visible) {
            Button("Delete All Conversations", role: .destructive) {
                chatStorage.deleteAllConversationsAndMemory()
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete all saved financial goals?", isPresented: $isConfirmingDeleteAllPlans, titleVisibility: .visible) {
            Button("Delete Saved Goals", role: .destructive) {
                chatStorage.deleteAllPlans()
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func privacyBinding(_ keyPath: WritableKeyPath<AIPrivacySettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { chatStorage.privacySettings[keyPath: keyPath] },
            set: { newValue in
                var updated = chatStorage.privacySettings
                updated[keyPath: keyPath] = newValue
                chatStorage.updatePrivacySettings(updated)
            }
        )
    }
}
