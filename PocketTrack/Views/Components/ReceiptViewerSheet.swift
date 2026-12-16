//
//  ReceiptViewerSheet.swift
//  PocketTrack
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Full-screen zoomable viewer for inspecting attached bill or receipt photos offline.
struct ReceiptViewerSheet: View {
    let imageData: Data
    let title: String

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1.0

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                #if canImport(UIKit)
                if let uiImage = UIImage(data: imageData) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .gesture(
                            MagnifyGesture()
                                .onChanged { value in
                                    scale = min(max(1.0, value.magnification), 4.0)
                                }
                                .onEnded { _ in
                                    if scale < 1.05 {
                                        performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                                            scale = 1.0
                                        }
                                    }
                                }
                        )
                        .onTapGesture(count: 2) {
                            performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                                scale = scale > 1.0 ? 1.0 : 2.0
                            }
                        }
                        .padding(12)
                        .accessibilityLabel("Receipt image")
                        .accessibilityHint("Double-tap or pinch to zoom")
                        .overlay(alignment: .bottom) {
                            if scale <= 1.02 {
                                Text("Pinch or double-tap to zoom")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(.white.opacity(0.85))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(.black.opacity(0.55), in: Capsule())
                                    .padding(.bottom, 16)
                                    .transition(.opacity)
                            }
                        }
                        .animation(AppMotion.smooth(reduceMotion), value: scale <= 1.02)
                } else {
                    missingContent
                }
                #else
                missingContent
                #endif
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbar {
                if scale > 1.05 {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Reset Zoom") {
                            performMotion(reduceMotion, animation: AppMotion.spring(reduceMotion)) {
                                scale = 1.0
                            }
                        }
                        .foregroundStyle(.white)
                    }
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        dismiss()
                    }
                    .foregroundStyle(.white)
                }
            }
        }
        .presentationDragIndicator(.visible)
    }

    private var missingContent: some View {
        ContentUnavailableView(
            "Unable to Display Receipt",
            systemImage: "photo.badge.exclamationmark",
            description: Text("The receipt image file is missing or unreadable.")
        )
        .foregroundStyle(.white)
    }
}
