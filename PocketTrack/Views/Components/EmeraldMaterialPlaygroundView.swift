//
//  EmeraldMaterialPlaygroundView.swift
//  PocketTrack
//
//  Functional user-facing Appearance & Motion customization experience.
//  Applies selected atmospheric style, motion intensity, orb animation,
//  and tactile haptic preferences immediately across PocketTrack.
//

import SwiftUI

typealias AppearanceAndMotionView = EmeraldMaterialPlaygroundView

struct EmeraldMaterialPlaygroundView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @AppStorage("appAppearance") private var appAppearanceRaw: String = AppAppearance.dark.rawValue
    @Bindable private var appearanceSettings = AppAppearanceSettings.shared
    @Bindable private var deepLinkRouter = DeepLinkRouter.shared
    @State private var runtimeObserver = AmbientRuntimeObserver.shared
    @State private var isScreenVisible = true

    private var appearanceBinding: Binding<AppAppearance> {
        Binding(
            get: { AppAppearance(rawValue: appAppearanceRaw) ?? .dark },
            set: {
                appAppearanceRaw = $0.rawValue
                AppHaptics.shared.subtleSelection()
            }
        )
    }

    private var backdropDiagnostics: AmbientMotionDiagnostics {
        AmbientMotionGate.diagnostics(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase,
            isVisible: isScreenVisible,
            isInferring: runtimeObserver.isLocalInferenceActive
        )
    }

    private var orbDiagnostics: AmbientMotionDiagnostics {
        AmbientMotionGate.diagnostics(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase,
            isVisible: isScreenVisible,
            isInferring: runtimeObserver.isLocalInferenceActive,
            isOrb: true
        )
    }

    private var combinedPauseReasons: [String] {
        var unique: [String] = []
        for reason in backdropDiagnostics.suspensionReasons + orbDiagnostics.suspensionReasons {
            if !unique.contains(reason) {
                unique.append(reason)
            }
        }
        return unique
    }

    private var previewStatusLabel: String {
        switch backdropDiagnostics.quality {
        case .full:
            return "Motion Active"
        case .balanced:
            return "Balanced · 24 fps"
        case .lightweight:
            return "Lightweight · \(backdropDiagnostics.targetFPS) fps"
        case .staticFallback:
            return "Paused"
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.xl) {
                liveAppearancePreviewCard

                if !combinedPauseReasons.isEmpty {
                    safetyPauseBanner(reasons: combinedPauseReasons)
                }

                atmosphericStyleSelector

                themeAppearanceCard

                motionAndHapticsCard

                runtimeDiagnosticsCard

                restoreDefaultsSection
            }
            .padding(.horizontal, AppTheme.Spacing.gutter)
            .padding(.vertical, AppTheme.Spacing.md)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .hidesFloatingEmeraldOrb()
        .navigationTitle("Appearance & Motion")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isScreenVisible = true
            deepLinkRouter.isCustomizingAppearance = true
            runtimeObserver.refreshSystemSignals()
        }
        .onDisappear {
            isScreenVisible = false
            deepLinkRouter.isCustomizingAppearance = false
        }
    }

    // MARK: - Live Preview

    private var liveAppearancePreviewCard: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            ZStack(alignment: .topLeading) {
                AppTheme.canvas

                EmeraldSilkView(
                    variation: appearanceSettings.backdropStyle,
                    intensityOverride: appearanceSettings.motionIntensity,
                    isVisible: isScreenVisible
                )

                VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(appearanceSettings.backdropStyle.rawValue)
                                .font(AppTheme.Typography.editorialDisplay)
                                .foregroundStyle(AppTheme.textPrimary)

                            Text(appearanceSettings.backdropStyle.subtitle)
                                .font(AppTheme.Typography.caption)
                                .foregroundStyle(AppTheme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 12)

                        EmeraldOrbSphereView(
                            visualState: .idle,
                            size: 56,
                            isAnimating: orbDiagnostics.effectiveShouldAnimate
                        )
                        .accessibilityHidden(true)
                    }

                    Spacer()

                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Preview Balance")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(AppTheme.textSecondary)
                            Text("₹42,850")
                                .font(AppTheme.Typography.heroAmount)
                                .foregroundStyle(AppTheme.textPrimary)
                        }

                        Spacer()

                        Label(
                            previewStatusLabel,
                            systemImage: backdropDiagnostics.effectiveShouldAnimate ? "sparkles" : "pause.circle"
                        )
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(backdropDiagnostics.effectiveShouldAnimate ? AppTheme.brandEmerald : AppTheme.textSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(AppTheme.surface.opacity(colorScheme == .dark ? 0.88 : 0.92)))
                        .overlay(Capsule().strokeBorder(AppTheme.separator.opacity(0.65), lineWidth: 0.6))
                    }
                }
                .padding(AppTheme.Spacing.lg)
            }
            .frame(height: 220)
            .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.hero, style: .continuous)
                    .strokeBorder(AppTheme.separator.opacity(0.75), lineWidth: 0.8)
            )
            .animation(AppMotion.smooth(reduceMotion), value: appearanceSettings.backdropStyle)
        }
    }

    private func safetyPauseBanner(reasons: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "shield.lefthalf.filled")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.warning)
                Text("Motion Paused Safely")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.textPrimary)
            }

            ForEach(reasons, id: \.self) { reason in
                Text("• \(reason)")
                    .font(.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
        .padding(AppTheme.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .fill(AppTheme.atmosphericSurface)
        )
        .overlay(
            RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                .strokeBorder(AppTheme.warning.opacity(0.35), lineWidth: 0.75)
        )
    }

    // MARK: - Style Selection Cards

    private var atmosphericStyleSelector: some View {
        VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
            FinancialSectionHeader(
                title: "Atmospheric Style",
                subtitle: "Applied across Home and PocketTrack Intelligence",
                useEditorialFont: true
            )

            VStack(spacing: AppTheme.Spacing.md) {
                ForEach(EmeraldSilkVariation.allCases) { style in
                    styleSelectionCard(style)
                }
            }
        }
    }

    private func styleSelectionCard(_ style: EmeraldSilkVariation) -> some View {
        let isSelected = appearanceSettings.backdropStyle == style

        return Button {
            guard appearanceSettings.backdropStyle != style else { return }
            AppHaptics.shared.subtleSelection()
            performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                appearanceSettings.backdropStyle = style
            }
        } label: {
            HStack(spacing: AppTheme.Spacing.md) {
                ZStack {
                    AppTheme.canvas
                    EmeraldSilkView(
                        variation: style,
                        intensityOverride: appearanceSettings.motionIntensity,
                        isVisible: isScreenVisible
                    )
                }
                .frame(width: 72, height: 72)
                .clipShape(RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.compact, style: .continuous)
                        .strokeBorder(AppTheme.separator.opacity(0.55), lineWidth: 0.6)
                )

                VStack(alignment: .leading, spacing: 4) {
                    Text(style.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(AppTheme.textPrimary)

                    Text(style.subtitle)
                        .font(AppTheme.Typography.caption)
                        .foregroundStyle(AppTheme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 8)

                ZStack {
                    Circle()
                        .strokeBorder(isSelected ? AppTheme.brandEmerald : AppTheme.separator, lineWidth: isSelected ? 0 : 1.2)
                        .frame(width: 24, height: 24)

                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(AppTheme.brandEmerald)
                            .transition(reduceMotion ? .opacity : .scale.combined(with: .opacity))
                    }
                }
                .animation(AppMotion.spring(reduceMotion), value: isSelected)
            }
            .padding(AppTheme.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: 88, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                    .fill(isSelected ? AppTheme.atmosphericSurface : AppTheme.surface)
            )
            .overlay(
                RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                    .strokeBorder(
                        isSelected ? AppTheme.brandEmerald : AppTheme.separator.opacity(0.75),
                        lineWidth: isSelected ? 1.8 : 0.7
                    )
            )
            .animation(AppMotion.snappy(reduceMotion), value: isSelected)
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityLabel("\(style.rawValue), \(style.subtitle)")
    }

    // MARK: - Theme, Motion & Haptic Controls

    private var themeAppearanceCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Color Appearance")
                    .font(AppTheme.Typography.editorialSection)
                    .foregroundStyle(AppTheme.textPrimary)

                Picker("Theme", selection: appearanceBinding) {
                    ForEach(AppAppearance.allCases) { appearance in
                        Text(appearance.displayName).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)

                Text("PocketTrack adapts to Dark Midnight Navy, Warm Porcelain Light, or follows your iPhone System setting.")
                    .font(AppTheme.Typography.caption)
                    .foregroundStyle(AppTheme.textSecondary)
            }
        }
    }

    private var motionAndHapticsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.md) {
                Text("Motion & Touch")
                    .font(AppTheme.Typography.editorialSection)
                    .foregroundStyle(AppTheme.textPrimary)

                Toggle("Ambient Background Motion", isOn: $appearanceSettings.ambientAnimationEnabled)
                    .tint(AppTheme.brandEmerald)

                Divider().overlay(AppTheme.separator.opacity(0.5))

                VStack(alignment: .leading, spacing: AppTheme.Spacing.xs) {
                    Text("Motion Intensity")
                        .font(.subheadline)
                        .foregroundStyle(AppTheme.textPrimary)

                    Picker("Motion Intensity", selection: $appearanceSettings.motionIntensity) {
                        ForEach(AmbientMotionIntensity.allCases) { intensity in
                            Text(intensity.displayName).tag(intensity)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!appearanceSettings.ambientAnimationEnabled && !appearanceSettings.orbAnimationEnabled)
                }

                Divider().overlay(AppTheme.separator.opacity(0.5))

                Toggle("Orb Animation", isOn: $appearanceSettings.orbAnimationEnabled)
                    .tint(AppTheme.brandEmerald)

                Divider().overlay(AppTheme.separator.opacity(0.5))

                Toggle("Tactile Haptics", isOn: $appearanceSettings.hapticsEnabled)
                    .tint(AppTheme.brandEmerald)
            }
        }
        .onChange(of: appearanceSettings.motionIntensity) { _, _ in
            AppHaptics.shared.subtleSelection()
        }
    }

    private var runtimeDiagnosticsCard: some View {
        SummaryCardView {
            VStack(alignment: .leading, spacing: AppTheme.Spacing.sm) {
                Text("Motion Diagnostics")
                    .font(AppTheme.Typography.editorialSection)
                    .foregroundStyle(AppTheme.textPrimary)

                LabeledContent("Render Quality", value: "\(backdropDiagnostics.quality.displayName) (\(backdropDiagnostics.targetFPS) fps)")
                    .font(.caption)
                LabeledContent("Thermal State", value: backdropDiagnostics.thermalStateLabel)
                    .font(.caption)
                LabeledContent("Low Power Mode", value: backdropDiagnostics.lowPowerMode ? "On" : "Off")
                    .font(.caption)

                if let adaptiveNotice = backdropDiagnostics.adaptiveNotice {
                    Text(adaptiveNotice)
                        .font(.caption2)
                        .foregroundStyle(AppTheme.textSecondary)
                }
            }
        }
    }

    private var restoreDefaultsSection: some View {
        Button {
            AppHaptics.shared.subtleSelection()
            performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                appearanceSettings.restoreDefaults()
            }
        } label: {
            Text("Restore Defaults")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(AppTheme.brandEmerald)
                .frame(maxWidth: .infinity, minHeight: 48)
                .background(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                        .fill(AppTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: AppTheme.Radius.group, style: .continuous)
                        .strokeBorder(AppTheme.separator.opacity(0.8), lineWidth: 0.75)
                )
        }
        .buttonStyle(TactileButtonStyle(pressedScale: 0.985))
    }
}

#Preview {
    NavigationStack {
        EmeraldMaterialPlaygroundView()
    }
}
