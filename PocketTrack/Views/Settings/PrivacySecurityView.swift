//
//  PrivacySecurityView.swift
//  PocketTrack
//
//  Settings screen for optional Face ID / Device Passcode App Lock and App Switcher privacy.
//

import SwiftUI

struct PrivacySecurityView: View {
    @Bindable var controller = AppLockController.shared

    var body: some View {
        List {
            Section {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill((controller.isAppLockEnabled ? AppTheme.brandEmerald : Color.secondary).opacity(0.14))
                            .frame(width: 44, height: 44)

                        Image(systemName: controller.isAppLockEnabled ? "lock.shield.fill" : "shield")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(controller.isAppLockEnabled ? AppTheme.brandEmerald : .secondary)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(controller.isAppLockEnabled ? "App Lock Enabled" : "App Lock Off")
                            .font(.headline)
                        Text("Method: \(controller.availability.displayName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

            if let errorMessage = controller.lastAuthErrorMessage {
                Section {
                    InlineNoticeView(message: errorMessage, tone: .warning)
                        .listRowInsets(EdgeInsets(top: 6, leading: 12, bottom: 6, trailing: 12))
                        .listRowBackground(Color.clear)
                }
            }

            Section("App Lock") {
                Toggle(
                    isOn: Binding(
                        get: { controller.isAppLockEnabled },
                        set: { desired in
                            Task {
                                await controller.setAppLockEnabled(desired)
                            }
                        }
                    )
                ) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Require Face ID or Passcode")
                            Text("Locks financial screens when reopening PocketTrack")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: controller.availability.systemImageName)
                    }
                }
                .disabled(controller.isAuthenticating || (!controller.availability.canProtectApp && !controller.isAppLockEnabled))

                if controller.isAppLockEnabled {
                    Picker(
                        "Require Unlock",
                        selection: Binding(
                            get: { controller.lockDelay },
                            set: { controller.setLockDelay($0) }
                        )
                    ) {
                        ForEach(AppLockDelay.allCases) { delay in
                            Text(delay.displayName).tag(delay)
                        }
                    }

                    Button {
                        controller.lockNow()
                    } label: {
                        Label("Lock PocketTrack Now", systemImage: "lock.fill")
                    }
                }
            }

            Section("App Switcher Privacy") {
                Toggle(
                    isOn: Binding(
                        get: { controller.hideFinancialInfoInAppSwitcher },
                        set: { controller.setHideInAppSwitcher($0) }
                    )
                ) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hide Balances in App Switcher")
                            Text("Covers sensitive screens before iOS captures app thumbnails")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } icon: {
                        Image(systemName: "eye.slash.fill")
                    }
                }
            }

            Section("What This Protects") {
                VStack(alignment: .leading, spacing: 8) {
                    Label("App Lock protects screen access inside PocketTrack and blocks background Shortcut logging while enabled.", systemImage: "checkmark.shield")
                    Label("Your local SwiftData database remains protected at rest by iOS Data Protection when your iPhone is locked.", systemImage: "internaldrive")
                    Label("App Lock is separate from Encrypted JSON Backups. Remember your chosen backup password — neither Face ID nor PocketTrack can recover it.", systemImage: "key.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.vertical, 4)
            }
        }
        .scrollContentBackground(.hidden)
        .background(EmeraldFlowBackdrop())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("App Lock & Privacy")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            controller.refreshAvailability()
            controller.clearErrorMessage()
        }
    }
}

#Preview {
    NavigationStack {
        PrivacySecurityView()
    }
}
