//
//  AppLockOverlayView.swift
//  PocketTrack
//
//  Opaque seamless Emerald Plasma privacy and authentication shield covering
//  sensitive financial screens while locked or in the iOS App Switcher.
//

import SwiftUI

struct AppLockOverlayView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var controller: AppLockController
    let isLockedOverlay: Bool
    let isActiveScene: Bool

    @State private var didAttemptAutoPromptForCurrentLock = false

    private var primaryInk: Color {
        colorScheme == .dark ? Color(hex: "#F2F5F8") : Color(hex: "#0B172C")
    }

    private var secondaryInk: Color {
        colorScheme == .dark ? Color(hex: "#A1ADBC") : Color(hex: "#4D5966")
    }

    private var lockStatusLabel: String {
        if isLockedOverlay {
            return controller.availability.displayName == "Unavailable"
                ? "Locked"
                : "Locked · \(controller.availability.displayName)"
        }
        return "Privacy Shield Active"
    }

    var body: some View {
        ZStack {
            SeamlessPrivacyAtmosphereBackground(
                colorScheme: colorScheme,
                reduceTransparency: reduceTransparency
            )

            VStack(spacing: AppTheme.Spacing.xl) {
                Spacer(minLength: AppTheme.Spacing.xl)

                // Interactive lock uses calm .locked plasma motion when foreground-active;
                // App Switcher cover stays strictly .static & immediate.
                EmeraldPlasmaView(
                    state: isLockedOverlay ? .locked : .static,
                    size: 112,
                    isVisible: isLockedOverlay && isActiveScene,
                    isInferring: false,
                    isOrbControl: false
                )
                .frame(width: 112, height: 112)
                .accessibilityHidden(true)

                VStack(spacing: AppTheme.Spacing.sm) {
                    Text("PocketTrack")
                        .font(AppTheme.Typography.editorialDisplay)
                        .foregroundStyle(primaryInk)

                    Text("Financial details hidden for privacy.")
                        .font(.subheadline)
                        .foregroundStyle(secondaryInk)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, AppTheme.Spacing.lg)

                    HStack(spacing: 6) {
                        Image(systemName: isLockedOverlay ? controller.availability.systemImageName : "lock.fill")
                            .font(.caption2.weight(.semibold))
                        Text(lockStatusLabel)
                            .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(AppTheme.brandEmerald)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(
                        Capsule().fill(
                            colorScheme == .dark
                                ? Color(hex: "#083D32").opacity(0.45)
                                : Color(hex: "#08734A").opacity(0.10)
                        )
                    )
                    .padding(.top, 2)
                }

                if isLockedOverlay {
                    if let errorMessage = controller.lastAuthErrorMessage {
                        InlineNoticeView(message: errorMessage, tone: .warning)
                            .padding(.horizontal, AppTheme.Spacing.lg)
                    }

                    Button {
                        Task {
                            await controller.unlockIfNeeded()
                        }
                    } label: {
                        HStack(spacing: AppTheme.Spacing.sm) {
                            if controller.isAuthenticating {
                                ProgressView()
                                    .tint(AppTheme.onBrandEmerald)
                            } else {
                                Image(systemName: controller.availability.systemImageName)
                            }
                            Text(controller.isAuthenticating ? "Authenticating…" : controller.availability.unlockActionTitle)
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.onBrandEmerald)
                        .frame(maxWidth: 260, minHeight: 48)
                        .background(
                            RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                                .fill(AppTheme.brandEmerald)
                        )
                    }
                    .buttonStyle(TactileButtonStyle(pressedScale: 0.98))
                    .disabled(controller.isAuthenticating)
                    .padding(.top, AppTheme.Spacing.xs)
                }

                Spacer(minLength: AppTheme.Spacing.xl)
            }
            .padding(AppTheme.Spacing.xl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.all)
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

/// Seamless, single-material opaque full-screen privacy canvas extending behind all safe areas
/// with multi-stop cubic-smooth emerald atmospheric light and zero horizontal seams.
struct SeamlessPrivacyAtmosphereBackground: View {
    let colorScheme: ColorScheme
    let reduceTransparency: Bool

    var body: some View {
        ZStack {
            // Solid opaque base guaranteed to conceal 100% of underlying financial views
            (colorScheme == .dark ? Color(hex: "#05090F") : Color(hex: "#F5F4F0"))
                .ignoresSafeArea(.all)

            if !reduceTransparency {
                if colorScheme == .dark {
                    // Continuous vertical midnight progression (#07121A -> #05090F)
                    LinearGradient(
                        stops: [
                            .init(color: Color(hex: "#07121A"), location: 0.00),
                            .init(color: Color(hex: "#061017"), location: 0.25),
                            .init(color: Color(hex: "#060D15"), location: 0.52),
                            .init(color: Color(hex: "#050A11"), location: 0.78),
                            .init(color: Color(hex: "#05090F"), location: 1.00)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(.all)

                    // Single localized smooth emerald light source centered gently around the sphere
                    GeometryReader { geo in
                        let maxDim = max(geo.size.width, geo.size.height)
                        RadialGradient(
                            stops: [
                                .init(color: Color(hex: "#083D32").opacity(0.62), location: 0.00),
                                .init(color: Color(hex: "#083D32").opacity(0.42), location: 0.18),
                                .init(color: Color(hex: "#071F21").opacity(0.26), location: 0.40),
                                .init(color: Color(hex: "#07121A").opacity(0.10), location: 0.68),
                                .init(color: Color(hex: "#05090F").opacity(0.00), location: 1.00)
                            ],
                            center: UnitPoint(x: 0.5, y: 0.38),
                            startRadius: 4,
                            endRadius: max(maxDim * 0.72, 360)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .ignoresSafeArea(.all)

                    StaticFineGrainOverlay(opacity: 0.014)
                        .ignoresSafeArea(.all)
                } else {
                    LinearGradient(
                        stops: [
                            .init(color: Color(hex: "#EAF2ED"), location: 0.00),
                            .init(color: Color(hex: "#EFF3F0"), location: 0.32),
                            .init(color: Color(hex: "#F3F3EF"), location: 0.68),
                            .init(color: Color(hex: "#F5F4F0"), location: 1.00)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .ignoresSafeArea(.all)

                    GeometryReader { geo in
                        let maxDim = max(geo.size.width, geo.size.height)
                        RadialGradient(
                            stops: [
                                .init(color: Color(hex: "#10B981").opacity(0.14), location: 0.00),
                                .init(color: Color(hex: "#D5EDE1").opacity(0.22), location: 0.32),
                                .init(color: Color(hex: "#F5F4F0").opacity(0.00), location: 1.00)
                            ],
                            center: UnitPoint(x: 0.5, y: 0.38),
                            startRadius: 4,
                            endRadius: max(maxDim * 0.68, 340)
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .ignoresSafeArea(.all)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
