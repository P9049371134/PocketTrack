//
//  EmeraldPlasmaView.swift
//  PocketTrack
//
//  Unified living Emerald Plasma renderer shared across:
//  - Floating Quick Action Orb (56–60 pt)
//  - PocketTrack Intelligence Empty Hero & Compact Header (112–140 pt / 28–32 pt)
//  - Native On-Device Voice Capture Listening Sphere (120–160 pt)
//  - Seamless Privacy & App Lock Screen (100–124 pt)
//  - Appearance & Motion Live Preview
//
//  Uses procedural Metal fragment shader (`EmeraldPlasma.metal`) integrated via SwiftUI
//  `ShaderLibrary.emeraldPlasmaShader`, with an automatic low-cost Canvas and static
//  fallback respecting motion safety gates and active local LLM inference.
//

import Observation
import SwiftUI

/// Unified visual states for every `EmeraldPlasmaView` instance across PocketTrack.
nonisolated enum EmeraldPlasmaState: Equatable, Sendable {
    case idle
    case pressed
    case expanded
    case selecting(angleRadians: Double)
    case listening
    case thinking
    case generating
    case success
    case locked
    case `static`

    var accessibilityStateDescription: String {
        switch self {
        case .idle: return "Ready"
        case .pressed: return "Pressed"
        case .expanded: return "Menu Expanded"
        case .selecting: return "Selecting Action"
        case .listening: return "Listening"
        case .thinking: return "Thinking"
        case .generating: return "Responding"
        case .success: return "Completed"
        case .locked: return "Locked"
        case .static: return "Paused"
        }
    }
}

/// Active rendering backend selected by `EmeraldPlasmaPolicy`.
nonisolated enum EmeraldPlasmaRenderMode: Equatable, Sendable {
    case metalShader
    case metalLowCost
    case canvasLightweight
    case staticCanvas
}

/// Pure, deterministic motion & rendering-budget resolver for `EmeraldPlasmaView`.
nonisolated struct EmeraldPlasmaPolicy: Equatable, Sendable {
    let quality: AdaptiveMotionQuality
    let renderMode: EmeraldPlasmaRenderMode
    let targetFPS: Int
    let isLowCost: Bool

    var shouldAnimate: Bool {
        targetFPS > 0 && renderMode != .staticCanvas
    }

    static func resolve(
        state: EmeraldPlasmaState,
        reduceMotion: Bool,
        reduceTransparency: Bool,
        lowPowerMode: Bool,
        thermalState: ProcessInfo.ThermalState,
        isPersistentSeriousThermal: Bool = false,
        isAppForegroundActive: Bool,
        isVisible: Bool,
        isInferring: Bool,
        preferenceEnabled: Bool = true,
        isOrbControl: Bool = false,
        forceCanvasFallback: Bool = false
    ) -> EmeraldPlasmaPolicy {
        let isInteractive: Bool = {
            switch state {
            case .pressed, .expanded, .selecting, .listening, .success:
                return true
            case .idle, .locked, .thinking, .generating, .static:
                return false
            }
        }()

        // Hard safety / accessibility / lifecycle static fallbacks
        if state == .static
            || reduceMotion
            || lowPowerMode
            || thermalState == .critical
            || (thermalState == .serious && isPersistentSeriousThermal)
            || !isAppForegroundActive
            || !isVisible
            || !preferenceEnabled {
            return EmeraldPlasmaPolicy(quality: .staticFallback, renderMode: .staticCanvas, targetFPS: 0, isLowCost: true)
        }

        // During active local AI inference, prioritize LLM stability under elevated thermal load
        if isInferring && thermalState == .serious {
            return EmeraldPlasmaPolicy(quality: .staticFallback, renderMode: .staticCanvas, targetFPS: 0, isLowCost: true)
        }

        // Reduce Transparency uses opaque lightweight canvas for active states, static when calm
        if reduceTransparency || forceCanvasFallback {
            if isInteractive || state == .generating {
                let fps = thermalState == .serious ? 15 : 24
                return EmeraldPlasmaPolicy(quality: .lightweight, renderMode: .canvasLightweight, targetFPS: fps, isLowCost: true)
            }
            return EmeraldPlasmaPolicy(quality: .staticFallback, renderMode: .staticCanvas, targetFPS: 0, isLowCost: true)
        }

        // Active AI inference / .generating yields Metal GPU cleanly to llama.cpp via 15 fps lightweight Canvas
        if state == .generating || isInferring {
            return EmeraldPlasmaPolicy(quality: .lightweight, renderMode: .canvasLightweight, targetFPS: 15, isLowCost: true)
        }

        // Elevated (non-persistent) thermal pressure steps down to lightweight Canvas at 12–15 fps
        if thermalState == .serious {
            let fps = isInteractive ? 15 : 12
            return EmeraldPlasmaPolicy(quality: .lightweight, renderMode: .canvasLightweight, targetFPS: fps, isLowCost: true)
        }

        // Fair thermal state reduces procedural complexity to 2-octave Metal at 24 fps
        if thermalState == .fair {
            return EmeraldPlasmaPolicy(quality: .balanced, renderMode: .metalLowCost, targetFPS: 24, isLowCost: true)
        }

        // Nominal thermal state
        switch state {
        case .static:
            return EmeraldPlasmaPolicy(quality: .staticFallback, renderMode: .staticCanvas, targetFPS: 0, isLowCost: true)

        case .generating:
            return EmeraldPlasmaPolicy(quality: .lightweight, renderMode: .canvasLightweight, targetFPS: 15, isLowCost: true)

        case .thinking:
            return EmeraldPlasmaPolicy(quality: .balanced, renderMode: .metalLowCost, targetFPS: 24, isLowCost: true)

        case .locked, .idle:
            return EmeraldPlasmaPolicy(quality: .full, renderMode: .metalShader, targetFPS: 24, isLowCost: false)

        case .pressed, .expanded, .selecting, .listening, .success:
            return EmeraldPlasmaPolicy(quality: .full, renderMode: .metalShader, targetFPS: 30, isLowCost: false)
        }
    }
}

/// Monotonic phase accumulator preventing visual jumps when transitioning across plasma states.
nonisolated struct EmeraldPlasmaPhaseClock: Sendable {
    private(set) var phase: Double
    private(set) var lastTimestamp: TimeInterval?

    init(initialPhase: Double = 1.4, initialTimestamp: TimeInterval? = nil) {
        self.phase = initialPhase
        self.lastTimestamp = initialTimestamp
    }

    /// Advances accumulated phase smoothly by `deltaTime * speed`, clamping large resume gaps.
    mutating func advance(to timestamp: TimeInterval, speed: Double) -> Double {
        defer { lastTimestamp = timestamp }
        guard let lastTimestamp else {
            return phase
        }
        let rawDelta = timestamp - lastTimestamp
        // Clamp spikes from background resume or timeline pauses so membranes never jump.
        let clampedDelta = min(max(rawDelta, 0.0), 0.08)
        phase += clampedDelta * max(speed, 0.0)
        // Wrap cleanly at a very large period without losing wave continuity
        if phase > 10_000.0 {
            phase = phase.truncatingRemainder(dividingBy: 10_000.0)
        }
        return phase
    }
}

/// Reference container holding monotonic phase state outside SwiftUI `@State` mutations
/// so `TimelineView` frames never modify view state during body evaluation.
private final class EmeraldPlasmaPhaseBox {
    var clock = EmeraldPlasmaPhaseClock()
}

// MARK: - Unified Emerald Plasma View

struct EmeraldPlasmaView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @Bindable private var appearanceSettings = AppAppearanceSettings.shared
    private var runtimeObserver = AmbientRuntimeObserver.shared

    var state: EmeraldPlasmaState = .idle
    var size: CGFloat = 58
    var audioLevel: Double = 0.0
    var isVisible: Bool = true
    var isInferring: Bool = false
    var isOrbControl: Bool = false
    var errorAccentMix: Double = 0.0
    var pulseTrigger: Int = 0
    var forceCanvasFallback: Bool = false

    @State private var phaseBox = EmeraldPlasmaPhaseBox()
    @State private var pulseProgress: Double = 0.0
    @State private var activePulseTask: Task<Void, Never>?

    private var preferenceEnabled: Bool {
        if state == .static { return false }
        if state == .locked { return true }
        return isOrbControl ? appearanceSettings.orbAnimationEnabled : true
    }

    private var policy: EmeraldPlasmaPolicy {
        let effectiveForeground = (scenePhase == .active) && runtimeObserver.isAppForegroundActive
        return EmeraldPlasmaPolicy.resolve(
            state: state,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            lowPowerMode: runtimeObserver.isLowPowerModeEnabled,
            thermalState: runtimeObserver.thermalState,
            isPersistentSeriousThermal: runtimeObserver.isPersistentSeriousThermalPressure(),
            isAppForegroundActive: effectiveForeground,
            isVisible: isVisible,
            isInferring: isInferring || (isOrbControl && runtimeObserver.isLocalInferenceActive),
            preferenceEnabled: preferenceEnabled,
            isOrbControl: isOrbControl,
            forceCanvasFallback: forceCanvasFallback
        )
    }

    private var intensitySpeedScale: Double {
        let base: Double
        switch state {
        case .idle: base = 0.85
        case .locked: base = 0.56
        case .pressed: base = 1.15
        case .expanded: base = 1.05
        case .selecting: base = 1.25
        case .listening: base = 1.18 + min(max(audioLevel, 0.0), 1.0) * 1.10
        case .thinking: base = 1.38
        case .generating: base = 1.32
        case .success: base = 1.20
        case .static: base = 0.0
        }
        return base * appearanceSettings.motionIntensity.speedMultiplier
    }

    private var stateOptics: (
        focusX: Double,
        focusY: Double,
        flowX: Double,
        flowY: Double,
        cyanMix: Double,
        sapphireMix: Double,
        gain: Double,
        compression: Double
    ) {
        let clampedAudio = min(max(audioLevel, 0.0), 1.0)
        switch state {
        case .idle:
            return (0.0, 0.0, 0.0, 0.0, 0.22, 0.34, 1.02, 1.0)
        case .locked:
            return (0.0, 0.0, 0.0, 0.0, 0.18, 0.40, 0.94, 1.0)
        case .pressed:
            return (0.0, 0.0, 0.0, 0.0, 0.30, 0.28, 1.26, 0.93)
        case .expanded:
            return (0.0, 0.0, 0.0, 0.0, 0.32, 0.30, 1.16, 1.06)
        case .selecting(let angleRadians):
            let fx = cos(angleRadians) * 0.55
            let fy = sin(angleRadians) * 0.55
            return (fx, fy, fx * 0.5, fy * 0.5, 0.42, 0.26, 1.24, 1.05)
        case .listening:
            return (0.0, 0.0, 0.0, -0.15, 0.48 + clampedAudio * 0.32, 0.36, 1.06 + clampedAudio * 0.52, 1.0 + clampedAudio * 0.09)
        case .thinking:
            return (0.0, 0.0, 0.20, -0.12, 0.64, 0.44, 1.12, 1.01)
        case .generating:
            return (0.0, 0.0, 0.65, -0.35, 0.54, 0.32, 1.15, 1.02)
        case .success:
            return (0.0, 0.0, 0.0, 0.0, 0.46, 0.24, 1.24, 1.04)
        case .static:
            return (0.0, 0.0, 0.0, 0.0, 0.20, 0.36, 0.98, 1.0)
        }
    }

    private var frameScaleFactor: CGFloat {
        guard !reduceMotion else { return 1.0 }
        switch state {
        case .pressed: return 0.92
        case .expanded: return 1.05
        case .selecting: return 1.07
        case .listening: return 1.0 + CGFloat(min(max(audioLevel, 0.0), 1.0) * 0.06)
        case .idle, .locked, .thinking, .generating, .success, .static: return 1.0
        }
    }

    private var paddedSpan: CGFloat {
        size * 1.44
    }

    var body: some View {
        let activePolicy = policy
        let optics = stateOptics
        let interval = activePolicy.targetFPS > 0 ? (1.0 / Double(activePolicy.targetFPS)) : 1.0

        Group {
            if activePolicy.shouldAnimate {
                TimelineView(.animation(minimumInterval: interval, paused: false)) { timeline in
                    let phase = phaseBox.clock.advance(
                        to: timeline.date.timeIntervalSinceReferenceDate,
                        speed: intensitySpeedScale
                    )
                    let idleBreath = (state == .idle || state == .locked) && !reduceMotion
                        ? (1.0 + sin(phase * 1.15) * 0.016)
                        : 1.0
                    plasmaLayer(phase: phase, optics: optics, mode: activePolicy.renderMode)
                        .scaleEffect(frameScaleFactor * idleBreath)
                }
            } else {
                plasmaLayer(phase: phaseBox.clock.phase, optics: optics, mode: activePolicy.renderMode)
                    .scaleEffect(frameScaleFactor)
            }
        }
        .frame(width: paddedSpan, height: paddedSpan)
        .animation(AppMotion.snappy(reduceMotion, duration: 0.22), value: state)
        .animation(AppMotion.snappy(reduceMotion, duration: 0.14), value: audioLevel)
        .onChange(of: state) { _, newState in
            if newState == .success {
                triggerControlledPulse()
            }
        }
        .onChange(of: pulseTrigger) { _, _ in
            triggerControlledPulse()
        }
        .onAppear {
            runtimeObserver.refreshSystemSignals()
        }
        .onDisappear {
            activePulseTask?.cancel()
            activePulseTask = nil
        }
    }

    @ViewBuilder
    private func plasmaLayer(
        phase: Double,
        optics: (
            focusX: Double,
            focusY: Double,
            flowX: Double,
            flowY: Double,
            cyanMix: Double,
            sapphireMix: Double,
            gain: Double,
            compression: Double
        ),
        mode: EmeraldPlasmaRenderMode
    ) -> some View {
        switch mode {
        case .metalShader, .metalLowCost:
            #if canImport(UIKit)
            if EmeraldPlasmaPipelineCache.shared.isSupported {
                let uniforms = EmeraldPlasmaUniforms(
                    resolutionAndTime: SIMD4<Float>(
                        Float(paddedSpan),
                        Float(paddedSpan),
                        Float(phase),
                        Float(min(max(errorAccentMix, 0.0), 1.0))
                    ),
                    focusAndDrive: SIMD4<Float>(
                        Float(optics.focusX),
                        Float(optics.focusY),
                        Float(optics.flowX),
                        Float(optics.flowY)
                    ),
                    energyParams: SIMD4<Float>(
                        Float(optics.cyanMix),
                        Float(optics.sapphireMix),
                        Float(optics.gain),
                        Float(optics.compression)
                    ),
                    runtimeParams: SIMD4<Float>(
                        Float(min(max(audioLevel, 0.0), 1.0)),
                        Float(pulseProgress),
                        Float(mode == .metalLowCost ? 1.0 : 0.0),
                        Float(colorScheme == .dark ? 1.0 : 0.0)
                    )
                )
                EmeraldPlasmaMetalSurface(uniforms: uniforms)
                    .frame(width: paddedSpan, height: paddedSpan)
                    .allowsHitTesting(false)
            } else {
                EmeraldPlasmaCanvasFallback(
                    phase: phase,
                    size: size,
                    audioLevel: audioLevel,
                    focusOffset: CGPoint(x: optics.focusX, y: optics.focusY),
                    cyanMix: optics.cyanMix,
                    sapphireMix: optics.sapphireMix,
                    errorAccentMix: errorAccentMix,
                    pulseProgress: pulseProgress,
                    isDark: colorScheme == .dark
                )
                .frame(width: paddedSpan, height: paddedSpan)
            }
            #else
            EmeraldPlasmaCanvasFallback(
                phase: phase,
                size: size,
                audioLevel: audioLevel,
                focusOffset: CGPoint(x: optics.focusX, y: optics.focusY),
                cyanMix: optics.cyanMix,
                sapphireMix: optics.sapphireMix,
                errorAccentMix: errorAccentMix,
                pulseProgress: pulseProgress,
                isDark: colorScheme == .dark
            )
            .frame(width: paddedSpan, height: paddedSpan)
            #endif

        case .canvasLightweight, .staticCanvas:
            EmeraldPlasmaCanvasFallback(
                phase: phase,
                size: size,
                audioLevel: audioLevel,
                focusOffset: CGPoint(x: optics.focusX, y: optics.focusY),
                cyanMix: optics.cyanMix,
                sapphireMix: optics.sapphireMix,
                errorAccentMix: errorAccentMix,
                pulseProgress: pulseProgress,
                isDark: colorScheme == .dark
            )
            .frame(width: paddedSpan, height: paddedSpan)
        }
    }

    private func triggerControlledPulse() {
        activePulseTask?.cancel()
        if reduceMotion {
            pulseProgress = 0.0
            return
        }
        pulseProgress = 0.01
        activePulseTask = Task { @MainActor in
            let steps = 16
            for step in 1...steps {
                guard !Task.isCancelled else { return }
                pulseProgress = Double(step) / Double(steps) * 1.18
                try? await Task.sleep(for: .milliseconds(22))
            }
            if !Task.isCancelled {
                pulseProgress = 0.0
            }
        }
    }
}

// MARK: - Lightweight Procedural SwiftUI Canvas & Static Fallback

/// CPU-lightweight procedural rendering fallback preserving the intersecting emerald plasma
/// membrane look with dark interior depth, cyan/sapphire accents, and zero rectangular borders.
struct EmeraldPlasmaCanvasFallback: View {
    let phase: Double
    let size: CGFloat
    var audioLevel: Double = 0.0
    var focusOffset: CGPoint = .zero
    var cyanMix: Double = 0.24
    var sapphireMix: Double = 0.34
    var errorAccentMix: Double = 0.0
    var pulseProgress: Double = 0.0
    var isDark: Bool = true

    var body: some View {
        Canvas(rendersAsynchronously: false) { context, canvasSize in
            let center = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let radius = (size * 0.5) * (1.0 + CGFloat(min(max(audioLevel, 0.0), 1.0)) * 0.06)
            let sphereRect = CGRect(
                x: center.x - radius,
                y: center.y - radius,
                width: radius * 2,
                height: radius * 2
            )

            // Soft localized outer aura (decays cleanly well inside canvas bounds)
            let auraRect = sphereRect.insetBy(dx: -radius * 0.28, dy: -radius * 0.28)
            context.fill(
                Circle().path(in: auraRect),
                with: .radialGradient(
                    Gradient(colors: [
                        Color(hex: "#10B981").opacity(isDark ? 0.24 : 0.14),
                        Color(hex: "#064E3B").opacity(isDark ? 0.10 : 0.04),
                        .clear
                    ]),
                    center: center,
                    startRadius: radius * 0.85,
                    endRadius: auraRect.width * 0.5
                )
            )

            // Deep transparent emerald interior negative space
            let coreHighlightCenter = CGPoint(
                x: center.x + focusOffset.x * radius * 0.28,
                y: center.y + focusOffset.y * radius * 0.28
            )
            context.fill(
                Circle().path(in: sphereRect),
                with: .radialGradient(
                    Gradient(stops: [
                        .init(color: Color(hex: "#021C19"), location: 0.0),
                        .init(color: Color(hex: "#064E3B").opacity(0.95), location: 0.68),
                        .init(color: Color(hex: "#10B981").opacity(0.88), location: 0.92),
                        .init(color: Color(hex: "#22D3EE").opacity(0.32 + cyanMix * 0.35), location: 1.0)
                    ]),
                    center: coreHighlightCenter,
                    startRadius: radius * 0.15,
                    endRadius: radius
                )
            )

            // Intersecting translucent energy membranes clipped softly inside the core
            context.drawLayer { layer in
                layer.clip(to: Circle().path(in: sphereRect))

                // Subtle sapphire depth veil in lower/back quadrant
                let sapphireRect = CGRect(
                    x: center.x - radius * 0.72,
                    y: center.y - radius * 0.22,
                    width: radius * 1.44,
                    height: radius * 1.24
                )
                layer.fill(
                    Ellipse().path(in: sapphireRect),
                    with: .radialGradient(
                        Gradient(colors: [
                            Color(hex: "#2563EB").opacity(0.24 * sapphireMix),
                            .clear
                        ]),
                        center: CGPoint(x: center.x, y: center.y + radius * 0.25),
                        startRadius: 2,
                        endRadius: radius * 0.85
                    )
                )

                let strandCount = size >= 72 ? 14 : 9
                for index in 0..<strandCount {
                    let frac = Double(index) / Double(max(strandCount - 1, 1))
                    let spread = (frac - 0.5) * radius * 0.78
                    let waveA = sin(phase * 0.85 + frac * 3.1) * radius * 0.30
                    let waveB = cos(phase * 0.72 + frac * 2.4) * radius * 0.26

                    // Sheet A
                    var pathA = Path()
                    pathA.move(to: CGPoint(x: center.x - radius * 1.05, y: center.y + spread * 0.7 + waveA * 0.35))
                    pathA.addCurve(
                        to: CGPoint(x: center.x + radius * 1.05, y: center.y - spread * 0.65 - waveB * 0.35),
                        control1: CGPoint(x: center.x - radius * 0.30, y: center.y - waveA + spread * 0.45),
                        control2: CGPoint(x: center.x + radius * 0.35, y: center.y + waveB - spread * 0.45)
                    )

                    let sheetColor = errorAccentMix > 0.3 && index % 3 == 0
                        ? AppTheme.warning
                        : (index % 2 == 0 ? Color(hex: "#34D399") : Color(hex: "#6FFFE0"))
                    let baseAlpha = 0.14 + 0.32 * sin(frac * .pi)
                    layer.stroke(
                        pathA,
                        with: .color(sheetColor.opacity(min(baseAlpha, 0.54))),
                        style: StrokeStyle(lineWidth: size >= 72 ? 1.35 : 0.95, lineCap: .round)
                    )

                    // Counter-flowing membrane
                    if index % 2 == 0 {
                        var pathB = Path()
                        pathB.move(to: CGPoint(x: center.x - radius * 0.65 + spread * 0.4, y: center.y - radius * 1.05))
                        pathB.addCurve(
                            to: CGPoint(x: center.x + radius * 0.65 - spread * 0.4, y: center.y + radius * 1.05),
                            control1: CGPoint(x: center.x + waveB * 0.85, y: center.y - radius * 0.28),
                            control2: CGPoint(x: center.x - waveA * 0.85, y: center.y + radius * 0.28)
                        )
                        layer.stroke(
                            pathB,
                            with: .color(Color(hex: "#22D3EE").opacity(0.10 + cyanMix * 0.22)),
                            style: StrokeStyle(lineWidth: size >= 72 ? 1.15 : 0.80, lineCap: .round)
                        )
                    }
                }
            }

            // Soft organic Fresnel edge luminescence (no crisp mechanical circle outline)
            context.stroke(
                Circle().path(in: sphereRect.insetBy(dx: 0.75, dy: 0.75)),
                with: .linearGradient(
                    Gradient(colors: [
                        Color(hex: "#6FFFE0").opacity(0.72),
                        Color(hex: "#10B981").opacity(0.28),
                        Color(hex: "#22D3EE").opacity(0.62)
                    ]),
                    startPoint: CGPoint(x: sphereRect.minX, y: sphereRect.minY),
                    endPoint: CGPoint(x: sphereRect.maxX, y: sphereRect.maxY)
                ),
                style: StrokeStyle(lineWidth: size >= 72 ? 1.8 : 1.35)
            )

            if pulseProgress > 0.01 && pulseProgress < 1.18 {
                let pRadius = radius * CGFloat(pulseProgress)
                let pulseRect = CGRect(
                    x: center.x - pRadius,
                    y: center.y - pRadius,
                    width: pRadius * 2,
                    height: pRadius * 2
                )
                context.stroke(
                    Circle().path(in: pulseRect),
                    with: .color(Color(hex: "#6FFFE0").opacity(max(0, 1.0 - pulseProgress) * 0.65)),
                    lineWidth: 1.5
                )
            }
        }
    }
}
