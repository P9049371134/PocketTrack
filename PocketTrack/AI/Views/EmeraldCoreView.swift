//
//  EmeraldCoreView.swift
//  PocketTrack
//
//  Unified PocketTrack Intelligence Emerald Plasma core with 7 semantic runtime states:
//  ready, listening (real audio-reactive), loadingModel, processing, generating, completed, error.
//  Renders cleanly on top of `EmeraldPlasmaView` so Intelligence, Voice Capture, and
//  Lock/Privacy surfaces share one living organic material.
//

import SwiftUI

enum EmeraldCoreState: Equatable, Sendable {
    case ready
    case listening
    case loadingModel
    case processing
    case generating
    case completed
    case error

    var label: String {
        switch self {
        case .ready: return "Ready"
        case .listening: return "Listening"
        case .loadingModel: return "Loading model"
        case .processing: return "Thinking"
        case .generating: return "Responding"
        case .completed: return "Completed"
        case .error: return "Attention needed"
        }
    }

    var plasmaState: EmeraldPlasmaState {
        switch self {
        case .ready:
            return .idle
        case .listening:
            return .listening
        case .loadingModel, .processing:
            return .thinking
        case .generating:
            return .generating
        case .completed:
            return .success
        case .error:
            return .idle
        }
    }
}

struct EmeraldCoreView: View {
    var state: EmeraldCoreState
    var size: CGFloat = 124
    var audioLevel: Double = 0.0
    var isVisible: Bool = true
    var overridePlasmaState: EmeraldPlasmaState? = nil

    @State private var completionPulseTrigger: Int = 0

    private var effectivePlasmaState: EmeraldPlasmaState {
        if let overridePlasmaState {
            return overridePlasmaState
        }
        return state.plasmaState
    }

    var body: some View {
        EmeraldPlasmaView(
            state: effectivePlasmaState,
            size: size,
            audioLevel: audioLevel,
            isVisible: isVisible,
            isInferring: state == .generating || state == .loadingModel,
            isOrbControl: false,
            errorAccentMix: state == .error ? 0.65 : 0.0,
            pulseTrigger: completionPulseTrigger
        )
        .frame(width: size, height: size)
        .onChange(of: state) { oldState, newState in
            if newState == .completed && oldState != .completed {
                completionPulseTrigger &+= 1
            }
        }
        .accessibilityLabel("PocketTrack Intelligence, \(state.label)")
    }
}
