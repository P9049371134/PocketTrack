//
//  EmeraldSilkView.swift
//  PocketTrack
//
//  Signature Emerald Intelligence atmospheric materials:
//  - Emerald Silk: fine flowing emerald silk strands with dimensional depth
//  - Midnight Aurora: soft luminous atmospheric gradients with slow organic movement
//  - Aurora Silk: midnight aurora layered with translucent silk ribbons
//
//  Bounded to 30fps when active and automatically suspended for user preferences,
//  Reduce Motion, Reduce Transparency, Low Power Mode, thermal pressure,
//  backgrounding, off-screen visibility, or active local AI inference.
//

import Observation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Adaptive visual motion tier driven cleanly by device thermal headroom, power state,
/// active local AI workloads, and user/accessibility preferences.
nonisolated enum AdaptiveMotionQuality: String, Equatable, Sendable {
    case full
    case balanced
    case lightweight
    case staticFallback

    var displayName: String {
        switch self {
        case .full: return "Full"
        case .balanced: return "Balanced"
        case .lightweight: return "Lightweight"
        case .staticFallback: return "Static"
        }
    }
}

/// Live observable mirror of process power, thermal, and app foreground state for ambient animations.
@Observable
@MainActor
final class AmbientRuntimeObserver {
    static let shared = AmbientRuntimeObserver()
    nonisolated static let defaultSustainedSeriousThermalInterval: TimeInterval = 45.0

    private(set) var isLowPowerModeEnabled: Bool
    private(set) var thermalState: ProcessInfo.ThermalState
    private(set) var isAppForegroundActive: Bool
    private(set) var seriousThermalEnteredAt: TimeInterval?
    var isLocalInferenceActive: Bool = false

    @ObservationIgnored private let notificationCenter: NotificationCenter
    @ObservationIgnored private let lowPowerModeProvider: () -> Bool
    @ObservationIgnored private let thermalStateProvider: () -> ProcessInfo.ThermalState
    @ObservationIgnored private let nowProvider: () -> TimeInterval
    @ObservationIgnored private let sustainedSeriousThermalInterval: TimeInterval
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var isObserving = false

    private convenience init() {
        self.init(
            notificationCenter: .default,
            lowPowerModeProvider: { ProcessInfo.processInfo.isLowPowerModeEnabled },
            thermalStateProvider: { ProcessInfo.processInfo.thermalState }
        )
    }

    init(
        notificationCenter: NotificationCenter = .default,
        lowPowerModeProvider: @escaping () -> Bool = { ProcessInfo.processInfo.isLowPowerModeEnabled },
        thermalStateProvider: @escaping () -> ProcessInfo.ThermalState = { ProcessInfo.processInfo.thermalState },
        nowProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sustainedSeriousThermalInterval: TimeInterval = AmbientRuntimeObserver.defaultSustainedSeriousThermalInterval,
        initialForegroundActive: Bool? = nil
    ) {
        self.notificationCenter = notificationCenter
        self.lowPowerModeProvider = lowPowerModeProvider
        self.thermalStateProvider = thermalStateProvider
        self.nowProvider = nowProvider
        self.sustainedSeriousThermalInterval = max(1.0, sustainedSeriousThermalInterval)

        let initialPower = lowPowerModeProvider()
        let initialThermal = thermalStateProvider()
        self.isLowPowerModeEnabled = initialPower
        self.thermalState = initialThermal
        if initialThermal == .serious || initialThermal == .critical {
            self.seriousThermalEnteredAt = nowProvider()
        } else {
            self.seriousThermalEnteredAt = nil
        }

        if let initialForegroundActive {
            self.isAppForegroundActive = initialForegroundActive
        } else {
            #if canImport(UIKit)
            self.isAppForegroundActive = UIApplication.shared.applicationState == .active
            #else
            self.isAppForegroundActive = true
            #endif
        }

        registerObservers()
    }

    isolated deinit {
        stopObserving()
    }

    func registerObservers() {
        stopObserving()
        isObserving = true

        var registered: [NSObjectProtocol] = [
            notificationCenter.addObserver(
                forName: .NSProcessInfoPowerStateDidChange,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isObserving else { return }
                    self.refreshSystemSignals()
                }
            },
            notificationCenter.addObserver(
                forName: ProcessInfo.thermalStateDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isObserving else { return }
                    self.refreshSystemSignals()
                }
            }
        ]

        #if canImport(UIKit)
        registered.append(
            notificationCenter.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isObserving else { return }
                    self.isAppForegroundActive = true
                    self.refreshSystemSignals()
                }
            }
        )
        registered.append(
            notificationCenter.addObserver(
                forName: UIApplication.didEnterBackgroundNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, self.isObserving else { return }
                    self.isAppForegroundActive = false
                }
            }
        )
        #endif

        observers = registered
    }

    func stopObserving() {
        isObserving = false
        for observer in observers {
            notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
    }

    var activeObserverCount: Int {
        observers.count
    }

    func refreshSystemSignals() {
        let updatedPower = lowPowerModeProvider()
        if isLowPowerModeEnabled != updatedPower {
            isLowPowerModeEnabled = updatedPower
        }

        let updatedThermal = thermalStateProvider()
        if thermalState != updatedThermal {
            thermalState = updatedThermal
        }

        if updatedThermal == .serious || updatedThermal == .critical {
            if seriousThermalEnteredAt == nil {
                seriousThermalEnteredAt = nowProvider()
            }
        } else {
            seriousThermalEnteredAt = nil
        }
    }

    func isPersistentSeriousThermalPressure(now: TimeInterval? = nil) -> Bool {
        guard thermalState == .serious, let enteredAt = seriousThermalEnteredAt else {
            return false
        }
        let current = now ?? nowProvider()
        return max(0, current - enteredAt) >= sustainedSeriousThermalInterval
    }

    func updateScenePhase(_ phase: ScenePhase) {
        let active = (phase == .active)
        if active {
            refreshSystemSignals()
        }
        if isAppForegroundActive != active {
            isAppForegroundActive = active
        }
    }
}

/// Structured diagnostics describing the effective ambient animation quality and any suspension reason.
struct AmbientMotionDiagnostics: Equatable, Sendable {
    let quality: AdaptiveMotionQuality
    let effectiveShouldAnimate: Bool
    let targetFPS: Int
    let suspensionReasons: [String]
    let adaptiveNotice: String?
    let reduceMotion: Bool
    let reduceTransparency: Bool
    let lowPowerMode: Bool
    let thermalStateLabel: String
    let scenePhaseLabel: String
    let isVisible: Bool
    let isInferring: Bool
    let forceStatic: Bool

    var statusSummary: String {
        switch quality {
        case .full: return "Active"
        case .balanced: return "Balanced"
        case .lightweight: return "Lightweight"
        case .staticFallback: return "Paused"
        }
    }
}

/// Evaluates adaptive ambient rendering quality (30 / 24 / 12 fps or static) and reports explicit diagnostics.
@MainActor
enum AmbientMotionGate {
    static func diagnostics(
        reduceMotion: Bool,
        reduceTransparency: Bool,
        scenePhase: ScenePhase,
        isVisible: Bool = true,
        isInferring: Bool = false,
        forceStatic: Bool = false,
        ambientAnimationEnabled: Bool? = nil,
        orbAnimationEnabled: Bool? = nil,
        isOrb: Bool = false,
        lowPowerMode: Bool? = nil,
        thermalState: ProcessInfo.ThermalState? = nil,
        isPersistentSeriousThermal: Bool? = nil,
        isForegroundOverride: Bool? = nil,
        observer: AmbientRuntimeObserver? = nil,
        settings: AppAppearanceSettings? = nil
    ) -> AmbientMotionDiagnostics {
        let resolvedObserver = observer ?? AmbientRuntimeObserver.shared
        let resolvedSettings = settings ?? AppAppearanceSettings.shared
        let ambientEnabled = ambientAnimationEnabled ?? resolvedSettings.ambientAnimationEnabled
        let orbEnabled = orbAnimationEnabled ?? resolvedSettings.orbAnimationEnabled
        let lowPower = lowPowerMode ?? resolvedObserver.isLowPowerModeEnabled
        let thermal = thermalState ?? resolvedObserver.thermalState
        let persistentSerious = isPersistentSeriousThermal
            ?? (thermalState == nil ? resolvedObserver.isPersistentSeriousThermalPressure() : false)
        let inferring = isInferring || resolvedObserver.isLocalInferenceActive
        let isForeground = isForegroundOverride ?? (resolvedObserver.isAppForegroundActive || scenePhase == .active)

        var reasons: [String] = []
        if forceStatic {
            reasons.append("Preview static pause enabled")
        }
        if !ambientEnabled && !isOrb {
            reasons.append("Ambient animation is turned off in Appearance & Motion")
        }
        if isOrb && !orbEnabled {
            reasons.append("Orb animation is turned off in Appearance & Motion")
        }
        if reduceMotion {
            reasons.append("Reduce Motion is enabled in iOS Accessibility")
        }
        if reduceTransparency {
            reasons.append("Reduce Transparency is enabled in iOS Accessibility")
        }
        if lowPower {
            reasons.append("Low Power Mode enabled")
        }
        if thermal == .critical || (thermal == .serious && persistentSerious) {
            reasons.append("Static fallback active while device temperature stays high (\(thermalLabel(thermal)))")
        }
        if !isForeground {
            reasons.append("Paused while PocketTrack is inactive")
        }
        if !isVisible {
            reasons.append("Paused while view is off-screen")
        }
        if inferring {
            reasons.append("Paused while local AI is generating")
        }

        let quality: AdaptiveMotionQuality
        let targetFPS: Int
        let adaptiveNotice: String?

        if !reasons.isEmpty {
            quality = .staticFallback
            targetFPS = 0
            adaptiveNotice = nil
        } else {
            switch thermal {
            case .nominal:
                quality = .full
                targetFPS = 30
                adaptiveNotice = nil
            case .fair:
                quality = .balanced
                targetFPS = 24
                adaptiveNotice = "Balanced 24 fps mode active."
            case .serious:
                quality = .lightweight
                targetFPS = 12
                adaptiveNotice = "Lightweight 12 fps mode active to balance responsiveness and battery."
            case .critical:
                quality = .staticFallback
                targetFPS = 0
                adaptiveNotice = nil
            @unknown default:
                quality = .balanced
                targetFPS = 24
                adaptiveNotice = nil
            }
        }

        return AmbientMotionDiagnostics(
            quality: quality,
            effectiveShouldAnimate: quality != .staticFallback,
            targetFPS: targetFPS,
            suspensionReasons: reasons,
            adaptiveNotice: adaptiveNotice,
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            lowPowerMode: lowPower,
            thermalStateLabel: thermalLabel(thermal),
            scenePhaseLabel: isForeground ? "Active" : sceneLabel(scenePhase),
            isVisible: isVisible,
            isInferring: inferring,
            forceStatic: forceStatic
        )
    }

    static func shouldAnimate(
        reduceMotion: Bool,
        reduceTransparency: Bool,
        scenePhase: ScenePhase,
        isVisible: Bool = true,
        isInferring: Bool = false,
        forceStatic: Bool = false,
        isOrb: Bool = false
    ) -> Bool {
        diagnostics(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase,
            isVisible: isVisible,
            isInferring: isInferring,
            forceStatic: forceStatic,
            isOrb: isOrb
        ).effectiveShouldAnimate
    }

    private static func thermalLabel(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "Nominal"
        case .fair: return "Fair"
        case .serious: return "Elevated"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private static func sceneLabel(_ phase: ScenePhase) -> String {
        switch phase {
        case .active: return "Active"
        case .inactive: return "Inactive"
        case .background: return "Background"
        @unknown default: return "Unknown"
        }
    }
}

/// Three signature atmospheric appearance designs available in Appearance & Motion.
enum EmeraldSilkVariation: String, CaseIterable, Identifiable, Sendable {
    case emeraldSilk = "Emerald Silk"
    case midnightAurora = "Midnight Aurora"
    case auroraSilk = "Aurora Silk"

    static let canvasStrands: EmeraldSilkVariation = .emeraldSilk
    static let layeredCurves: EmeraldSilkVariation = .midnightAurora
    static let meshAurora: EmeraldSilkVariation = .auroraSilk

    var id: String { rawValue }

    var persistenceKey: String {
        switch self {
        case .emeraldSilk: return "emeraldSilk"
        case .midnightAurora: return "midnightAurora"
        case .auroraSilk: return "auroraSilk"
        }
    }

    static func from(persistenceKey: String?) -> EmeraldSilkVariation {
        guard let persistenceKey else { return .emeraldSilk }
        switch persistenceKey {
        case "emeraldSilk", "Canvas Silk Strands", EmeraldSilkVariation.emeraldSilk.rawValue:
            return .emeraldSilk
        case "midnightAurora", "Layered Translucent Curves", EmeraldSilkVariation.midnightAurora.rawValue:
            return .midnightAurora
        case "auroraSilk", "Mesh Aurora + Silk", EmeraldSilkVariation.auroraSilk.rawValue:
            return .auroraSilk
        default:
            return .emeraldSilk
        }
    }

    var subtitle: String {
        switch self {
        case .emeraldSilk:
            return "Fine flowing emerald silk strands with dimensional depth."
        case .midnightAurora:
            return "Soft luminous atmospheric gradients with slow organic movement."
        case .auroraSilk:
            return "A combination of midnight aurora and translucent silk ribbons."
        }
    }
}

/// Signature Emerald Intelligence atmospheric header backdrop.
/// Concentrated strictly in the upper viewport and fades cleanly into `AppTheme.canvas`
/// so lower financial figures remain crisp and legible.
struct EmeraldSilkView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @Bindable private var appearanceSettings = AppAppearanceSettings.shared

    var variation: EmeraldSilkVariation? = nil
    var intensityOverride: AmbientMotionIntensity? = nil
    var isVisible: Bool = true
    var isInferring: Bool = false
    var forceStatic: Bool = false

    private var activeVariation: EmeraldSilkVariation {
        variation ?? appearanceSettings.backdropStyle
    }

    private var activeIntensity: AmbientMotionIntensity {
        intensityOverride ?? appearanceSettings.motionIntensity
    }

    private var diagnostics: AmbientMotionDiagnostics {
        AmbientMotionGate.diagnostics(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase,
            isVisible: isVisible,
            isInferring: isInferring,
            forceStatic: forceStatic
        )
    }

    var body: some View {
        let diag = diagnostics
        let interval = diag.targetFPS > 0 ? (1.0 / Double(diag.targetFPS)) : 1.0

        ZStack(alignment: .top) {
            AppTheme.canvas
                .ignoresSafeArea()

            if !reduceTransparency {
                if diag.effectiveShouldAnimate {
                    TimelineView(.animation(minimumInterval: interval, paused: false)) { timeline in
                        let wrappedSeconds = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600.0)
                        silkHeaderContent(
                            phase: wrappedSeconds * activeIntensity.speedMultiplier,
                            amplitude: activeIntensity.amplitudeMultiplier,
                            quality: diag.quality
                        )
                    }
                } else {
                    silkHeaderContent(
                        phase: 0.95,
                        amplitude: activeIntensity.amplitudeMultiplier,
                        quality: .staticFallback
                    )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            AmbientRuntimeObserver.shared.refreshSystemSignals()
        }
    }

    private func silkHeaderContent(phase: Double, amplitude: Double, quality: AdaptiveMotionQuality) -> some View {
        GeometryReader { geo in
            let headerHeight = min(max(geo.size.height * 0.44, 240), 360)
            let silkCountFull = quality == .full ? 22 : (quality == .balanced ? 13 : 8)
            let auroraSilkCount = quality == .full ? 15 : (quality == .balanced ? 10 : 6)
            let allowGrain = (quality == .full || quality == .staticFallback)

            ZStack(alignment: .top) {
                switch activeVariation {
                case .emeraldSilk:
                    emeraldRadialBed(phase: phase, amplitude: amplitude, width: geo.size.width, height: headerHeight)
                    silkStrandsCanvas(
                        phase: phase,
                        amplitude: amplitude,
                        size: CGSize(width: geo.size.width, height: headerHeight),
                        strandCount: silkCountFull
                    )
                    if allowGrain {
                        StaticFineGrainOverlay(opacity: colorScheme == .dark ? 0.024 : 0.014)
                            .frame(height: headerHeight)
                    }

                case .midnightAurora:
                    midnightAuroraCurtains(
                        phase: phase,
                        amplitude: amplitude,
                        width: geo.size.width,
                        height: headerHeight,
                        quality: quality
                    )
                    if allowGrain {
                        StaticFineGrainOverlay(opacity: colorScheme == .dark ? 0.020 : 0.012)
                            .frame(height: headerHeight)
                    }

                case .auroraSilk:
                    midnightAuroraCurtains(
                        phase: phase,
                        amplitude: amplitude,
                        width: geo.size.width,
                        height: headerHeight,
                        quality: quality
                    )
                    silkStrandsCanvas(
                        phase: phase * 1.08,
                        amplitude: amplitude,
                        size: CGSize(width: geo.size.width, height: headerHeight),
                        strandCount: auroraSilkCount,
                        ribbonLuminanceBoost: 1.12
                    )
                    if allowGrain {
                        StaticFineGrainOverlay(opacity: colorScheme == .dark ? 0.022 : 0.013)
                            .frame(height: headerHeight)
                    }
                }

                // Smooth cubic-like fade to 100% opaque canvas so lower financial sections remain unblemished
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: AppTheme.canvas.opacity(0.08), location: 0.42),
                        .init(color: AppTheme.canvas.opacity(0.32), location: 0.64),
                        .init(color: AppTheme.canvas.opacity(0.72), location: 0.84),
                        .init(color: AppTheme.canvas.opacity(0.95), location: 0.95),
                        .init(color: AppTheme.canvas, location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: headerHeight)
            }
        }
        .ignoresSafeArea()
    }

    // MARK: - Atmospheric Layers

    private func emeraldRadialBed(phase: Double, amplitude: Double, width: CGFloat, height: CGFloat) -> some View {
        let driftX = 0.72 + sin(phase * 0.75) * (0.12 * amplitude)
        let driftY = 0.16 + cos(phase * 0.58) * (0.07 * amplitude)

        return ZStack {
            RadialGradient(
                colors: [
                    AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.34 : 0.18),
                    AppTheme.atmosphericSurface.opacity(colorScheme == .dark ? 0.88 : 0.55),
                    Color.clear
                ],
                center: UnitPoint(x: driftX, y: driftY),
                startRadius: 12,
                endRadius: max(width * 0.96, 320)
            )

            RadialGradient(
                colors: [
                    Color(hex: colorScheme == .dark ? "#0D5C46" : "#86EFAC")
                        .opacity(colorScheme == .dark ? 0.32 : 0.22),
                    Color.clear
                ],
                center: UnitPoint(x: 0.26 + cos(phase * 0.62) * (0.10 * amplitude), y: 0.08),
                startRadius: 8,
                endRadius: max(width * 0.72, 240)
            )
        }
        .frame(height: height)
    }

    private func silkStrandsCanvas(
        phase: Double,
        amplitude: Double,
        size: CGSize,
        strandCount: Int,
        ribbonLuminanceBoost: Double = 1.0
    ) -> some View {
        Canvas(rendersAsynchronously: false) { context, canvasSize in
            let w = canvasSize.width
            let h = canvasSize.height
            guard w > 0, h > 0 else { return }

            for index in 0..<strandCount {
                let t = Double(index) / Double(max(strandCount - 1, 1))
                let spread = (t - 0.5) * 96.0
                let primaryWave = sin(phase * 1.15 + t * 3.1) * (30.0 * amplitude)
                let secondaryWave = cos(phase * 0.92 + t * 2.3) * (22.0 * amplitude)
                let endpointDrift = sin(phase * 0.74 + t * 1.8) * (18.0 * amplitude)

                var path = Path()
                let start = CGPoint(x: w * 0.34 + spread * 0.45 + endpointDrift * 0.55, y: -18)
                let end = CGPoint(x: w * 1.10, y: h * (0.48 + t * 0.24) + endpointDrift)
                let ctrl1 = CGPoint(
                    x: w * (0.44 + t * 0.15) + primaryWave,
                    y: h * (0.34 + t * 0.11) + spread * 0.35
                )
                let ctrl2 = CGPoint(
                    x: w * (0.76 - t * 0.09) + secondaryWave,
                    y: h * (0.44 + t * 0.14) - primaryWave * 0.42
                )

                path.move(to: start)
                path.addCurve(to: end, control1: ctrl1, control2: ctrl2)

                let crest = 0.72 + 0.28 * sin(phase * 1.45 + t * 4.0)
                let rawOpacity = (colorScheme == .dark
                    ? (0.12 + 0.34 * sin(t * .pi))
                    : (0.08 + 0.20 * sin(t * .pi))) * crest * ribbonLuminanceBoost
                let baseOpacity = min(max(rawOpacity, 0.04), colorScheme == .dark ? 0.56 : 0.34)
                let lineWidth = 0.85 + 0.85 * sin(t * .pi)

                let strandColor = colorScheme == .dark
                    ? Color(hex: "#6EE7B7").opacity(baseOpacity)
                    : AppTheme.brandEmerald.opacity(baseOpacity)

                context.stroke(
                    path,
                    with: .linearGradient(
                        Gradient(colors: [
                            strandColor.opacity(0.25),
                            strandColor,
                            strandColor.opacity(0.14)
                        ]),
                        startPoint: start,
                        endPoint: end
                    ),
                    lineWidth: lineWidth
                )
            }
        }
        .frame(height: size.height)
    }

    @ViewBuilder
    private func midnightAuroraCurtains(
        phase: Double,
        amplitude: Double,
        width: CGFloat,
        height: CGFloat,
        quality: AdaptiveMotionQuality
    ) -> some View {
        let swayA = sin(phase * 0.90) * (0.16 * amplitude)
        let swayB = cos(phase * 0.72) * (0.12 * amplitude)

        ZStack {
            if #available(iOS 18.0, *), quality != .lightweight {
                let mx = Float(0.55 + swayA)
                let my = Float(0.38 + swayB * 0.65)
                let topMid = Float(0.48 - swayB * 0.4)
                let meshPoints: [SIMD2<Float>] = [
                    SIMD2(0.0, 0.0), SIMD2(topMid, 0.0), SIMD2(1.0, 0.0),
                    SIMD2(0.0, 0.48), SIMD2(mx, my), SIMD2(1.0, 0.52),
                    SIMD2(0.0, 1.0), SIMD2(0.5, 1.0), SIMD2(1.0, 1.0)
                ]
                let meshColors: [Color] = colorScheme == .dark
                    ? [
                        Color(hex: "#070B12"), Color(hex: "#0C352C"), Color(hex: "#115E49"),
                        Color(hex: "#091829"), Color(hex: "#14533F"), Color(hex: "#0B2E38"),
                        Color(hex: "#070B12"), Color(hex: "#070B12"), Color(hex: "#070B12")
                    ]
                    : [
                        Color(hex: "#F5F4F0"), Color(hex: "#DCF1E6"), Color(hex: "#BFE8D4"),
                        Color(hex: "#E8EFF4"), Color(hex: "#D5EFE2"), Color(hex: "#DCEBE7"),
                        Color(hex: "#F5F4F0"), Color(hex: "#F5F4F0"), Color(hex: "#F5F4F0")
                    ]
                MeshGradient(
                    width: 3,
                    height: 3,
                    points: meshPoints,
                    colors: meshColors
                )
                .frame(height: height)
            } else {
                auroraCurtainCanvas(phase: phase, amplitude: amplitude, width: width, height: height)
            }

            // Moving luminous aurora curtain bands so organic drift stays vivid across hardware and displays
            let lobes = auroraLobes(swayA: swayA, swayB: swayB)
            Canvas(rendersAsynchronously: false) { context, canvasSize in
                let w = canvasSize.width
                let h = canvasSize.height
                guard w > 0, h > 0 else { return }

                for lobe in lobes {
                    let rect = CGRect(
                        x: (lobe.cx - lobe.rx) * w,
                        y: (lobe.cy - lobe.ry) * h,
                        width: lobe.rx * 2 * w,
                        height: lobe.ry * 2 * h
                    )
                    context.fill(
                        Ellipse().path(in: rect),
                        with: .radialGradient(
                            Gradient(colors: [lobe.color, .clear]),
                            center: CGPoint(x: lobe.cx * w, y: lobe.cy * h),
                            startRadius: 4,
                            endRadius: max(rect.width, rect.height) * 0.5
                        )
                    )
                }
            }
            .frame(height: height)
        }
    }

    private struct AuroraLobeSpec {
        let cx: Double
        let cy: Double
        let rx: Double
        let ry: Double
        let color: Color
    }

    private func auroraLobes(swayA: Double, swayB: Double) -> [AuroraLobeSpec] {
        if colorScheme == .dark {
            return [
                AuroraLobeSpec(cx: 0.70 + swayA, cy: 0.24 + swayB * 0.5, rx: 0.48, ry: 0.42, color: Color(hex: "#34D399").opacity(0.20)),
                AuroraLobeSpec(cx: 0.30 - swayB, cy: 0.16 - swayA * 0.4, rx: 0.42, ry: 0.34, color: Color(hex: "#0EA5E9").opacity(0.12)),
                AuroraLobeSpec(cx: 0.54 + swayB * 0.8, cy: 0.38 + swayA * 0.35, rx: 0.52, ry: 0.36, color: Color(hex: "#10B981").opacity(0.15))
            ]
        }
        return [
            AuroraLobeSpec(cx: 0.70 + swayA, cy: 0.22 + swayB * 0.5, rx: 0.48, ry: 0.40, color: Color(hex: "#10B981").opacity(0.14)),
            AuroraLobeSpec(cx: 0.28 - swayB, cy: 0.16 - swayA * 0.4, rx: 0.44, ry: 0.34, color: Color(hex: "#08734A").opacity(0.09)),
            AuroraLobeSpec(cx: 0.54 + swayB * 0.8, cy: 0.36 + swayA * 0.35, rx: 0.50, ry: 0.36, color: Color(hex: "#34D399").opacity(0.11))
        ]
    }

    private func auroraCurtainCanvas(phase: Double, amplitude: Double, width: CGFloat, height: CGFloat) -> some View {
        let sway = sin(phase * 0.85) * (0.12 * amplitude)
        return RadialGradient(
            colors: [
                AppTheme.brandEmerald.opacity(colorScheme == .dark ? 0.32 : 0.16),
                AppTheme.atmosphericSurface.opacity(colorScheme == .dark ? 0.85 : 0.48),
                .clear
            ],
            center: UnitPoint(x: 0.65 + sway, y: 0.22),
            startRadius: 12,
            endRadius: max(width * 0.9, 300)
        )
        .frame(height: height)
    }
}
