//
//  EmeraldOrbView.swift
//  PocketTrack
//
//  Emerald Orb 2.0 & Quarter-Circle Radial Quick Action Menu:
//  - Layered translucent living emerald sphere with 3 independently precessing
//    3D orbital rings passing cleanly in front of and behind the core
//  - Responsive visual states: Idle, Touch Down, Long Press, Selecting, Release, Cancelled
//  - Single coherent gesture state machine supporting:
//      * Single tap -> Quick Capture
//      * ~0.30s long press -> expands 4 actions along a 90° quarter-circle (up & left)
//      * Continuous press-drag-release with central dead zone, forgiving angular
//        sectors, selection hysteresis, drag-back cancellation, tap fallback & VoiceOver
//  - Prepared UIKit tactile haptics gated cleanly by user preference
//

import SwiftUI

enum EmeraldOrbAction: String, CaseIterable, Identifiable, Sendable {
    case askAI
    case voiceCapture
    case scanReceipt
    case quickCapture

    var id: String { rawValue }

    /// Display order clockwise-to-counterclockwise along the upper-left quarter-circle arc (top to left).
    static let radialOrder: [EmeraldOrbAction] = [.askAI, .voiceCapture, .scanReceipt, .quickCapture]

    var title: String {
        switch self {
        case .askAI: return "Ask AI"
        case .voiceCapture: return "Voice Capture"
        case .scanReceipt: return "Scan Receipt"
        case .quickCapture: return "Quick Capture"
        }
    }

    var systemImage: String {
        switch self {
        case .askAI: return "sparkles"
        case .voiceCapture: return "mic.fill"
        case .scanReceipt: return "doc.viewfinder"
        case .quickCapture: return "bolt.fill"
        }
    }
}

/// Interactive visual state of the living Emerald Orb sphere.
enum EmeraldOrbVisualState: Equatable, Sendable {
    case idle
    case touchDown
    case longPress
    case selecting(angleRadians: Double)
    case release
    case cancelled
}

/// Coherent gesture state machine for the floating Emerald Orb and quarter-circle radial menu.
enum RadialOrbGestureState: Equatable, Sendable {
    case idle
    case pressing
    case expanded
    case selecting(EmeraldOrbAction)
    case committed(EmeraldOrbAction)
    case cancelled

    var isMenuVisible: Bool {
        switch self {
        case .expanded, .selecting:
            return true
        case .idle, .pressing, .committed, .cancelled:
            return false
        }
    }

    var selectedAction: EmeraldOrbAction? {
        if case .selecting(let action) = self {
            return action
        }
        return nil
    }
}

/// Pure, resolution-independent geometry & hit-testing math for the 90° quarter-circle radial menu.
nonisolated struct RadialOrbGeometry: Sendable {
    static let deadZoneRadius: CGFloat = 34
    static let defaultRadius: CGFloat = 138
    static let minRadius: CGFloat = 120
    static let maxRadius: CGFloat = 155
    static let hysteresisDegrees: Double = 6.0
    static let edgeGraceDegrees: Double = 26.0
    static let outerCancelMargin: CGFloat = 94.0

    /// Action arc angles in standard UIKit/SwiftUI coordinates (degrees: -90° = straight up, -180° = straight left).
    static let actionAnglesDegrees: [(action: EmeraldOrbAction, angleDeg: Double)] = [
        (.askAI, -92.0),
        (.voiceCapture, -120.7),
        (.scanReceipt, -149.3),
        (.quickCapture, -178.0)
    ]

    /// Computes an adaptive arc radius in `[120, 155]` based on available container dimensions.
    static func adaptiveRadius(for containerSize: CGSize) -> CGFloat {
        guard containerSize.width > 0, containerSize.height > 0 else {
            return defaultRadius
        }
        let widthBound = containerSize.width * 0.34
        let heightBound = containerSize.height * 0.24
        let proposed = min(widthBound, heightBound)
        return min(max(proposed, minRadius), maxRadius)
    }

    /// Returns the offset `(dx, dy)` relative to the orb center for `action` at `radius`.
    static func offset(for action: EmeraldOrbAction, radius: CGFloat) -> CGPoint {
        guard let angleDeg = actionAnglesDegrees.first(where: { $0.action == action })?.angleDeg else {
            return .zero
        }
        let rad = angleDeg * .pi / 180.0
        return CGPoint(x: cos(rad) * radius, y: sin(rad) * radius)
    }

    /// Evaluates whether `translation` relative to the orb center selects a valid radial action.
    /// - Returns: The selected action, or `nil` if within central dead zone, beyond outer cancel radius,
    ///   or outside the upper-left quarter-circle selection corridor.
    static func evaluateSelection(
        translation: CGSize,
        radius: CGFloat,
        currentSelection: EmeraldOrbAction? = nil
    ) -> EmeraldOrbAction? {
        let dx = Double(translation.width)
        let dy = Double(translation.height)
        let distance = hypot(dx, dy)

        if distance < Double(deadZoneRadius) {
            return nil
        }

        if distance > Double(radius + outerCancelMargin) {
            return nil
        }

        // atan2 yields (-180°, 180°]. Our quarter-circle spans [-178°, -92°].
        // Allow wraparound right past -180° (into +154°..+180°) as a slight downward-left overshoot grace.
        var angleDeg = atan2(dy, dx) * 180.0 / .pi
        if angleDeg > 0 && angleDeg >= (180.0 - edgeGraceDegrees) {
            angleDeg -= 360.0
        }

        let minValidDeg = -178.0 - edgeGraceDegrees
        let maxValidDeg = -92.0 + edgeGraceDegrees
        guard angleDeg >= minValidDeg && angleDeg <= maxValidDeg else {
            return nil
        }

        var bestAction: EmeraldOrbAction?
        var bestEffectiveDistance = Double.greatestFiniteMagnitude

        for item in actionAnglesDegrees {
            var angularDiff = abs(angleDeg - item.angleDeg)
            if item.action == currentSelection {
                angularDiff = max(0, angularDiff - hysteresisDegrees)
            }
            if angularDiff < bestEffectiveDistance {
                bestEffectiveDistance = angularDiff
                bestAction = item.action
            }
        }

        return bestAction
    }

    static func angleRadians(for action: EmeraldOrbAction) -> Double {
        let deg = actionAnglesDegrees.first(where: { $0.action == action })?.angleDeg ?? -135.0
        return deg * .pi / 180.0
    }
}

/// Authoritative geometry output placing the floating Emerald Orb consistently above the visible tab bar.
nonisolated struct FloatingOrbLayoutMetrics: Equatable, Sendable {
    let orbDiameter: CGFloat
    let trailingMargin: CGFloat
    let bottomOffsetFromContainerSafeArea: CGFloat
    let gapAboveTabBar: CGFloat
}

/// Computes single-source-of-truth floating orb placement without double-counting safe-area insets.
nonisolated struct FloatingOrbLayoutCalculator: Sendable {
    static let standardOrbDiameter: CGFloat = 56
    static let accessibilityOrbDiameter: CGFloat = 58
    static let trailingMargin: CGFloat = 18
    static let gapAboveTabBar: CGFloat = 14
    static let fallbackTabBarChromeHeight: CGFloat = 49

    /// - Parameters:
    ///   - containerSafeBottom: Bottom safe-area inset of the container hosting `EmeraldOrbControl`
    ///     (hardware Home Indicator inset when hosted as a sibling of `TabView`).
    ///   - reportedTabSafeBottom: Unmodified bottom safe-area inset measured at the active tab's root
    ///     inside `TabView`, outside any scroll-view clearance padding.
    ///   - isAccessibilitySize: Whether an accessibility Dynamic Type size is active.
    static func metrics(
        containerSafeBottom: CGFloat,
        reportedTabSafeBottom: CGFloat,
        isAccessibilitySize: Bool = false
    ) -> FloatingOrbLayoutMetrics {
        let measuredTabChrome = reportedTabSafeBottom > 0
            ? max(0, reportedTabSafeBottom - containerSafeBottom)
            : fallbackTabBarChromeHeight
        let effectiveTabChrome = measuredTabChrome > 1 ? measuredTabChrome : fallbackTabBarChromeHeight
        let diameter = isAccessibilitySize ? accessibilityOrbDiameter : standardOrbDiameter

        return FloatingOrbLayoutMetrics(
            orbDiameter: diameter,
            trailingMargin: trailingMargin,
            bottomOffsetFromContainerSafeArea: effectiveTabChrome + gapAboveTabBar,
            gapAboveTabBar: gapAboveTabBar
        )
    }
}

// MARK: - Emerald Plasma Floating Orb

/// Living organic Emerald Plasma sphere shared with the floating Quick Action control
/// and interactive radial quick-action gesture states.
struct EmeraldOrbSphereView: View {
    var isExpanded: Bool = false
    var visualState: EmeraldOrbVisualState? = nil
    var size: CGFloat = FloatingOrbLayoutCalculator.standardOrbDiameter
    var isAnimating: Bool = true
    var isInferring: Bool = false

    private var effectiveState: EmeraldOrbVisualState {
        if let visualState { return visualState }
        return isExpanded ? .longPress : .idle
    }

    private var plasmaState: EmeraldPlasmaState {
        guard isAnimating else { return .static }
        switch effectiveState {
        case .idle, .cancelled:
            return .idle
        case .touchDown:
            return .pressed
        case .longPress:
            return .expanded
        case .selecting(let angleRadians):
            return .selecting(angleRadians: angleRadians)
        case .release:
            return .success
        }
    }

    var body: some View {
        EmeraldPlasmaView(
            state: plasmaState,
            size: size,
            isVisible: isAnimating,
            isInferring: isInferring,
            isOrbControl: true
        )
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - Quarter-Circle Radial Quick Action Overlay Control

/// Floating Emerald Orb control with tap-to-Quick-Capture, ~0.30s long-press 90° quarter-circle
/// radial menu, continuous drag-to-select with hysteresis, drag-back cancellation, tap selection,
/// and accessible VoiceOver actions.
struct EmeraldOrbControl: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    var isVisible: Bool = true
    var isInferring: Bool = false
    var orbVisualSize: CGFloat = FloatingOrbLayoutCalculator.standardOrbDiameter
    var trailingMargin: CGFloat = FloatingOrbLayoutCalculator.trailingMargin
    var bottomClearance: CGFloat = FloatingOrbLayoutCalculator.fallbackTabBarChromeHeight + FloatingOrbLayoutCalculator.gapAboveTabBar
    var isScrollDimmed: Bool = false
    let onSelect: (EmeraldOrbAction) -> Void

    @Bindable private var appearanceSettings = AppAppearanceSettings.shared

    @State private var gestureState: RadialOrbGestureState = .idle
    @State private var orbVisualState: EmeraldOrbVisualState = .idle
    @State private var didLeaveDeadZone = false
    @State private var holdTimerTask: Task<Void, Never>?
    @State private var orbCenterInContainer: CGPoint = .zero
    @State private var commitLockAction: EmeraldOrbAction?
    @State private var menuExpandProgress: CGFloat = 0.0

    private let longPressDelayMs: UInt64 = 300
    private let actionButtonSize: CGFloat = 50
    private let coordinateSpaceName = "EmeraldOrbRadialSpace"

    private var shouldAnimateIdle: Bool {
        AmbientMotionGate.shouldAnimate(
            reduceMotion: reduceMotion,
            reduceTransparency: reduceTransparency,
            scenePhase: scenePhase,
            isVisible: isVisible,
            isInferring: false,
            isOrb: true
        )
    }

    var body: some View {
        GeometryReader { geo in
            let radius = RadialOrbGeometry.adaptiveRadius(for: geo.size)

            ZStack(alignment: .bottomTrailing) {
                if gestureState.isMenuVisible {
                    Color.black.opacity(reduceTransparency ? 0.66 : 0.50)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture {
                            cancelMenu()
                        }
                        .transition(.opacity)
                }

                // Quarter-circle radial buttons positioned upward and leftward around the orb center
                if gestureState.isMenuVisible, orbCenterInContainer != .zero {
                    radialButtonsOverlay(radius: radius)
                        .transition(.opacity)
                }

                orbTrigger(adaptiveRadius: radius)
                    .padding(.trailing, trailingMargin)
                    .padding(.bottom, max(8, bottomClearance))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .coordinateSpace(name: coordinateSpaceName)
        }
    }

    private func orbTrigger(adaptiveRadius: CGFloat) -> some View {
        let scrollYieldOpacity: Double = (isScrollDimmed && !gestureState.isMenuVisible && gestureState == .idle) ? 0.36 : 1.0
        let scrollYieldScale: CGFloat = (isScrollDimmed && !gestureState.isMenuVisible && gestureState == .idle && !reduceMotion) ? 0.92 : 1.0

        return EmeraldOrbSphereView(
            isExpanded: gestureState.isMenuVisible,
            visualState: orbVisualState,
            size: orbVisualSize,
            isAnimating: shouldAnimateIdle,
            isInferring: isInferring
        )
        .frame(width: orbVisualSize, height: orbVisualSize)
        .opacity(scrollYieldOpacity)
        .scaleEffect(scrollYieldScale)
        .animation(AppMotion.snappy(reduceMotion, duration: 0.20), value: isScrollDimmed)
        .background(
            GeometryReader { orbGeo in
                let frame = orbGeo.frame(in: .named(coordinateSpaceName))
                let center = CGPoint(x: frame.midX, y: frame.midY)
                Color.clear
                    .onAppear {
                        orbCenterInContainer = center
                    }
                    .onChange(of: frame) { _, newFrame in
                        orbCenterInContainer = CGPoint(x: newFrame.midX, y: newFrame.midY)
                    }
            }
        )
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .named(coordinateSpaceName))
                .onChanged { value in
                    handleDragChanged(value, radius: adaptiveRadius)
                }
                .onEnded { value in
                    handleDragEnded(value, radius: adaptiveRadius)
                }
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(gestureState.isMenuVisible ? "Close quick actions" : "Quick Capture")
        .accessibilityHint("Tap to open Quick Capture, or use custom actions for Ask AI, Voice Capture, Scan Receipt, and Quick Capture.")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: EmeraldOrbAction.askAI.title) {
            commitAction(.askAI)
        }
        .accessibilityAction(named: EmeraldOrbAction.voiceCapture.title) {
            commitAction(.voiceCapture)
        }
        .accessibilityAction(named: EmeraldOrbAction.scanReceipt.title) {
            commitAction(.scanReceipt)
        }
        .accessibilityAction(named: EmeraldOrbAction.quickCapture.title) {
            commitAction(.quickCapture)
        }
    }

    // MARK: - Quarter-Circle Radial Buttons

    private func radialButtonsOverlay(radius: CGFloat) -> some View {
        let currentSelection = gestureState.selectedAction

        return ZStack {
            // Concise selection indicator near center above orb when dragging
            if didLeaveDeadZone {
                selectionStatusBadge(for: currentSelection)
                    .position(
                        x: max(108, orbCenterInContainer.x - radius * 0.48),
                        y: max(60, orbCenterInContainer.y - radius - 52)
                    )
                    .transition(.opacity)
            }

            ForEach(Array(EmeraldOrbAction.radialOrder.enumerated()), id: \.element.id) { index, action in
                radialButton(
                    action: action,
                    index: index,
                    radius: radius,
                    currentSelection: currentSelection
                )
            }
        }
    }

    private func selectionStatusBadge(for action: EmeraldOrbAction?) -> some View {
        Text(action?.title ?? "Cancel")
            .font(.caption.weight(.semibold))
            .foregroundStyle(action != nil ? AppTheme.brandEmerald : AppTheme.textSecondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(colorScheme == .dark ? Color(hex: "#121B29") : Color.white))
            .overlay(
                Capsule().strokeBorder(
                    action != nil ? AppTheme.brandEmerald.opacity(0.65) : AppTheme.separator,
                    lineWidth: 0.85
                )
            )
            .shadow(color: .black.opacity(colorScheme == .dark ? 0.35 : 0.14), radius: 8, y: 4)
            .allowsHitTesting(false)
    }

    private func radialButton(
        action: EmeraldOrbAction,
        index: Int,
        radius: CGFloat,
        currentSelection: EmeraldOrbAction?
    ) -> some View {
        let offset = RadialOrbGeometry.offset(for: action, radius: radius)
        let activeProgress = reduceMotion ? 1.0 : menuExpandProgress
        let targetPos = CGPoint(
            x: orbCenterInContainer.x + offset.x * activeProgress,
            y: orbCenterInContainer.y + offset.y * activeProgress
        )
        let isSelected = currentSelection == action
        let isDimmed = (currentSelection != nil && !isSelected)
        let surfaceFill = colorScheme == .dark ? Color(hex: "#131D2D") : Color.white

        return ZStack {
            Button {
                commitAction(action)
            } label: {
                ZStack {
                    Circle()
                        .fill(isSelected ? AppTheme.brandEmerald : surfaceFill)
                        .frame(width: actionButtonSize, height: actionButtonSize)
                        .interactiveControlGlass(
                            in: Circle(),
                            fallbackFill: isSelected ? AppTheme.brandEmerald : surfaceFill
                        )
                        .overlay {
                            if isSelected {
                                Circle().fill(AppTheme.brandEmerald)
                            }
                        }

                    Image(systemName: action.systemImage)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : AppTheme.brandEmerald)
                }
                .frame(width: actionButtonSize, height: actionButtonSize)
                .overlay(
                    Circle().strokeBorder(
                        isSelected
                            ? AppTheme.brandEmerald
                            : AppTheme.separator.opacity(colorScheme == .dark ? 0.85 : 1.0),
                        lineWidth: isSelected ? 1.5 : 0.85
                    )
                )
                .shadow(
                    color: (isSelected ? AppTheme.brandEmerald : .black).opacity(colorScheme == .dark ? 0.36 : 0.16),
                    radius: isSelected ? 10 : 7,
                    y: 4
                )
            }
            .buttonStyle(.plain)
            .frame(minWidth: 48, minHeight: 48)
            .scaleEffect(reduceMotion ? 1.0 : (isSelected ? 1.16 : (isDimmed ? 0.92 : 1.0)))
            .opacity(isDimmed ? 0.68 : 1.0)
            .animation(
                AppMotion.snappy(reduceMotion, duration: 0.18)
                    .map { $0.delay(gestureState.isMenuVisible ? Double(index) * 0.015 : 0) },
                value: isSelected
            )
            .accessibilityLabel(action.title)

            // Concise readable label arranged clear of neighboring radial buttons
            radialLabelBadge(action: action, isSelected: isSelected, isDimmed: isDimmed)
                .offset(labelOffset(for: action))
                .allowsHitTesting(false)
        }
        .position(targetPos)
    }

    private func labelOffset(for action: EmeraldOrbAction) -> CGSize {
        switch action {
        case .askAI:
            return CGSize(width: 0, height: -38)
        case .voiceCapture:
            return CGSize(width: -76, height: 0)
        case .scanReceipt:
            return CGSize(width: -74, height: 0)
        case .quickCapture:
            return CGSize(width: -80, height: 0)
        }
    }

    private func radialLabelBadge(action: EmeraldOrbAction, isSelected: Bool, isDimmed: Bool) -> some View {
        Text(action.title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(isSelected ? AppTheme.onBrandEmerald : AppTheme.textPrimary)
            .lineLimit(1)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                Capsule().fill(
                    isSelected
                        ? AppTheme.brandEmerald
                        : (colorScheme == .dark ? Color(hex: "#111927").opacity(0.94) : Color.white.opacity(0.96))
                )
            )
            .overlay(
                Capsule().strokeBorder(
                    isSelected ? AppTheme.brandEmerald : AppTheme.separator.opacity(0.75),
                    lineWidth: 0.75
                )
            )
            .opacity(isDimmed ? 0.72 : 1.0)
            .animation(AppMotion.snappy(reduceMotion, duration: 0.16), value: isSelected)
    }

    // MARK: - Single Coherent Gesture Engine

    private func handleDragChanged(_ value: DragGesture.Value, radius: CGFloat) {
        let localDelta = CGSize(
            width: value.location.x - orbCenterInContainer.x,
            height: value.location.y - orbCenterInContainer.y
        )
        let travelFromStart = hypot(value.translation.width, value.translation.height)

        switch gestureState {
        case .idle:
            gestureState = .pressing
            didLeaveDeadZone = false
            commitLockAction = nil
            orbVisualState = .touchDown
            AppHaptics.shared.prepareOrbTouchDown()
            scheduleLongPressExpansion()

        case .pressing:
            if travelFromStart > 22 {
                // Fast swipe away before long-press completes -> cancel tap/hold safely
                holdTimerTask?.cancel()
                holdTimerTask = nil
                gestureState = .cancelled
                orbVisualState = .cancelled
            }

        case .expanded, .selecting:
            if hypot(localDelta.width, localDelta.height) >= RadialOrbGeometry.deadZoneRadius {
                didLeaveDeadZone = true
            }
            let evaluated = RadialOrbGeometry.evaluateSelection(
                translation: localDelta,
                radius: radius,
                currentSelection: gestureState.selectedAction
            )

            if evaluated != gestureState.selectedAction {
                AppHaptics.shared.radialSelectionChanged(to: evaluated)
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.16)) {
                    if let evaluated {
                        gestureState = .selecting(evaluated)
                        orbVisualState = .selecting(angleRadians: RadialOrbGeometry.angleRadians(for: evaluated))
                    } else {
                        gestureState = .expanded
                        orbVisualState = .longPress
                    }
                }
            }

        case .committed, .cancelled:
            break
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value, radius: CGFloat) {
        holdTimerTask?.cancel()
        holdTimerTask = nil

        let travel = hypot(value.translation.width, value.translation.height)

        switch gestureState {
        case .pressing:
            if travel < 16 {
                commitAction(.quickCapture)
            } else {
                resetToIdle(cancelled: true)
            }

        case .selecting(let chosen):
            commitAction(chosen)

        case .expanded:
            let localDelta = CGSize(
                width: value.location.x - orbCenterInContainer.x,
                height: value.location.y - orbCenterInContainer.y
            )
            if didLeaveDeadZone {
                // Dragged out into invalid/cancel area or back into center after selecting -> cancel cleanly
                let finalHit = RadialOrbGeometry.evaluateSelection(
                    translation: localDelta,
                    radius: radius,
                    currentSelection: nil
                )
                if let finalHit {
                    commitAction(finalHit)
                } else {
                    cancelMenu()
                }
            } else if travel < 12 {
                // Long pressed cleanly without dragging: keep expanded open for tap-based selection
                orbVisualState = .longPress
            } else {
                cancelMenu()
            }

        case .idle, .committed, .cancelled:
            resetToIdle(cancelled: false)
        }
    }

    private func scheduleLongPressExpansion() {
        holdTimerTask?.cancel()
        let delayMs = longPressDelayMs
        holdTimerTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, gestureState == .pressing else { return }
            AppHaptics.shared.orbLongPressActivated()
            performMotion(reduceMotion, animation: .spring(response: 0.28, dampingFraction: 0.82)) {
                gestureState = .expanded
                orbVisualState = .longPress
                menuExpandProgress = 1.0
            }
        }
    }

    private func commitAction(_ action: EmeraldOrbAction) {
        guard commitLockAction == nil else { return }
        commitLockAction = action
        holdTimerTask?.cancel()
        holdTimerTask = nil
        AppHaptics.shared.orbActionCommitted()

        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.20)) {
            gestureState = .committed(action)
            orbVisualState = .release
            didLeaveDeadZone = false
            menuExpandProgress = 0.0
        }

        onSelect(action)

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(180))
            resetToIdle(cancelled: false)
        }
    }

    private func cancelMenu() {
        holdTimerTask?.cancel()
        holdTimerTask = nil
        AppHaptics.shared.resetRadialSelectionTracking()
        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.22)) {
            gestureState = .cancelled
            orbVisualState = .cancelled
            didLeaveDeadZone = false
            menuExpandProgress = 0.0
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            if gestureState == .cancelled {
                gestureState = .idle
                orbVisualState = .idle
            }
        }
    }

    private func resetToIdle(cancelled: Bool) {
        commitLockAction = nil
        didLeaveDeadZone = false
        AppHaptics.shared.resetRadialSelectionTracking()
        performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion, duration: 0.20)) {
            gestureState = .idle
            orbVisualState = cancelled ? .cancelled : .idle
            menuExpandProgress = 0.0
        }
        if cancelled {
            orbVisualState = .idle
        }
    }
}
