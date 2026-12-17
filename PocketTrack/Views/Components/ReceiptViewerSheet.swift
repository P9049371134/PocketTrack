//
//  ReceiptViewerSheet.swift
//  PocketTrack
//
//  Full-screen receipt inspection sheet with one-shot off-main-actor image decoding,
//  smooth accumulated pinch-to-zoom, clamped panning when zoomed, double-tap toggle,
//  and Reset Zoom control.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

struct ReceiptViewerSheet: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss

    let imageData: Data
    var title: String = "Receipt"

    @State private var committedScale: CGFloat = 1.0
    @GestureState private var gestureMagnification: CGFloat = 1.0
    @State private var committedOffset: CGSize = .zero
    @GestureState private var gestureDrag: CGSize = .zero
    #if canImport(UIKit)
    @State private var decodedImage: UIImage?
    @State private var isDecoding = true
    #endif

    private var effectiveScale: CGFloat {
        min(max(1.0, committedScale * gestureMagnification), 5.0)
    }

    private var effectiveOffset: CGSize {
        guard effectiveScale > 1.01 else { return .zero }
        return CGSize(
            width: committedOffset.width + gestureDrag.width,
            height: committedOffset.height + gestureDrag.height
        )
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                ZStack {
                    Color.black.ignoresSafeArea()

                    #if canImport(UIKit)
                    if let decodedImage {
                        Image(uiImage: decodedImage)
                            .resizable()
                            .scaledToFit()
                            .scaleEffect(effectiveScale)
                            .offset(clampedOffset(effectiveOffset, scale: effectiveScale, in: geometry.size))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .contentShape(Rectangle())
                            .gesture(zoomAndPanGesture(in: geometry.size))
                            .onTapGesture(count: 2) {
                                performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                                    if committedScale > 1.15 {
                                        committedScale = 1.0
                                        committedOffset = .zero
                                    } else {
                                        committedScale = 2.5
                                    }
                                }
                            }
                            .accessibilityLabel("\(title) image")
                            .accessibilityHint("Double-tap or pinch to zoom receipt image")
                    } else if isDecoding {
                        ProgressView()
                            .tint(.white)
                    } else {
                        ContentUnavailableView(
                            "Unable to Load Receipt",
                            systemImage: "photo.badge.exclamationmark",
                            description: Text("The saved receipt image could not be decoded.")
                        )
                        .foregroundStyle(.white)
                    }
                    #endif
                }
            }
            #if canImport(UIKit)
            .task(id: imageData) {
                isDecoding = true
                let data = imageData
                let decoded = await Task.detached(priority: .userInitiated) {
                    UIImage(data: data)
                }.value
                guard !Task.isCancelled else { return }
                decodedImage = decoded
                isDecoding = false
            }
            #endif
            .overlay(alignment: .bottom) {
                if effectiveScale > 1.05 {
                    Text("\(String(format: "%.1fx", effectiveScale))")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.black.opacity(0.68)))
                        .padding(.bottom, AppTheme.Spacing.lg)
                        .accessibilityHidden(true)
                } else {
                    Text("Pinch or double-tap to zoom")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.bottom, AppTheme.Spacing.lg)
                        .accessibilityHidden(true)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if effectiveScale > 1.05 {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Reset Zoom") {
                            performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                                committedScale = 1.0
                                committedOffset = .zero
                            }
                        }
                        .foregroundStyle(AppTheme.brandEmerald)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    private func zoomAndPanGesture(in viewport: CGSize) -> some Gesture {
        let magnify = MagnifyGesture()
            .updating($gestureMagnification) { value, state, _ in
                state = value.magnification
            }
            .onEnded { value in
                let nextScale = min(max(1.0, committedScale * value.magnification), 5.0)
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                    committedScale = nextScale
                    if nextScale <= 1.02 {
                        committedOffset = .zero
                    } else {
                        committedOffset = clampedOffset(committedOffset, scale: nextScale, in: viewport)
                    }
                }
            }

        let drag = DragGesture()
            .updating($gestureDrag) { value, state, _ in
                if committedScale > 1.02 {
                    state = value.translation
                }
            }
            .onEnded { value in
                guard committedScale > 1.02 else { return }
                let proposed = CGSize(
                    width: committedOffset.width + value.translation.width,
                    height: committedOffset.height + value.translation.height
                )
                performMotion(reduceMotion, animation: AppMotion.snappy(reduceMotion)) {
                    committedOffset = clampedOffset(proposed, scale: committedScale, in: viewport)
                }
            }

        return SimultaneousGesture(magnify, drag)
    }

    private func clampedOffset(_ offset: CGSize, scale: CGFloat, in viewport: CGSize) -> CGSize {
        guard scale > 1.0 else { return .zero }
        let maxX = max(0, (viewport.width * (scale - 1.0)) * 0.55)
        let maxY = max(0, (viewport.height * (scale - 1.0)) * 0.55)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, -maxY), maxY)
        )
    }
}
