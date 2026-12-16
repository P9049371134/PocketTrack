//
//  AppLockOverlayView.swift
//  PocketTrack
//
//  Opaque privacy and authentication shield covering sensitive financial screens
//  while locked or visible in the iOS App Switcher.
//

import SwiftUI

struct AppLockOverlayView: View {
    @Bindable var controller: AppLockController
    let isLockedOverlay: Bool
    let isActiveScene: Bool

    @State private var didAttemptAutoPromptForCurrentLock = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(.ultraThickMaterial)
                .ignoresSafeArea()

            AppTheme.screenBackground
                .opacity(0.78)
                .ignoresSafeArea()

            VStack(spacing: 20) {
                ZStack {
                    Circle()
                        .fill(AppTheme.brandEmerald.opacity(0.14))
                        .frame(width: 84, height: 84)

                    Image(systemName: isLockedOverlay ? controller.availability.systemImageName : "lock.shield.fill")
                        .font(.system(size: 36, weight: .semibold))
                        .foregroundStyle(AppTheme.brandEmerald)
                }

                VStack(spacing: 8) {
                    Text("PocketTrack")
                        .font(.title2.weight(.bold))

                    Text(
                        isLockedOverlay
                        ? "Unlock to view your balances, budgets, receipts, and transactions."
                        : "Financial details hidden for privacy."
                    )
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                }

                if isLockedOverlay {
                    if let errorMessage = controller.lastAuthErrorMessage {
                        InlineNoticeView(message: errorMessage, tone: .warning)
                            .padding(.horizontal, 24)
                    }

                    Button {
                        Task {
                            await controller.unlockIfNeeded()
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if controller.isAuthenticating {
                                ProgressView()
                                    .tint(.white)
                            } else {
                                Image(systemName: controller.availability.systemImageName)
                            }
                            Text(controller.isAuthenticating ? "Authenticating..." : controller.availability.unlockActionTitle)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: 260)
                        .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(AppTheme.brandEmerald)
                    .disabled(controller.isAuthenticating)
                }
            }
            .padding(24)
        }
        .accessibilityElement(children: .contain)
        .task(id: "\(isLockedOverlay)-\(isActiveScene)") {
            guard isLockedOverlay else {
                didAttemptAutoPromptForCurrentLock = false
                return
            }
            guard isActiveScene, !didAttemptAutoPromptForCurrentLock else {
                return
            }
            didAttemptAutoPromptForCurrentLock = true
            await controller.unlockIfNeeded()
        }
    }
}
