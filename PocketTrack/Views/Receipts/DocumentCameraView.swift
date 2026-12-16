//
//  DocumentCameraView.swift
//  PocketTrack
//
//  Native VisionKit `VNDocumentCameraViewController` wrapper with hardware
//  and permission checks for scanning physical receipts offline.
//

import SwiftUI
#if canImport(UIKit)
import UIKit
#endif
#if canImport(VisionKit)
import VisionKit
#endif

/// Runtime availability & permission helper for VisionKit's document camera.
@MainActor
enum DocumentCameraAccessHelper {
    static var isSupported: Bool {
        #if canImport(VisionKit) && canImport(UIKit)
        VNDocumentCameraViewController.isSupported && CameraAccessHelper.isCameraHardwareAvailable
        #else
        false
        #endif
    }

    static func requestAccessIfNeeded() async -> Result<Void, CameraAccessHelper.CameraAvailabilityError> {
        guard isSupported else {
            return .failure(.hardwareUnavailable)
        }
        return await CameraAccessHelper.requestCameraAccessIfNeeded()
    }
}

#if canImport(VisionKit) && canImport(UIKit)
/// Presents the native iOS document scanner with edge detection, perspective correction,
/// and multi-page capture, returning JPEG `Data` for each scanned page.
struct DocumentCameraView: UIViewControllerRepresentable {
    let onPagesScanned: ([Data]) -> Void
    let onError: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: VNDocumentCameraViewController, context: Context) {}

    final class Coordinator: NSObject, VNDocumentCameraViewControllerDelegate {
        private let parent: DocumentCameraView

        init(parent: DocumentCameraView) {
            self.parent = parent
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFinishWith scan: VNDocumentCameraScan
        ) {
            var pages: [Data] = []
            pages.reserveCapacity(scan.pageCount)

            for index in 0..<scan.pageCount {
                let image = scan.imageOfPage(at: index)
                if let jpegData = image.jpegData(compressionQuality: 0.92) {
                    pages.append(jpegData)
                }
            }

            parent.dismiss()
            if pages.isEmpty {
                parent.onError("No readable receipt pages were captured. Please try again.")
            } else {
                parent.onPagesScanned(pages)
            }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            parent.dismiss()
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController,
            didFailWithError error: Error
        ) {
            parent.dismiss()
            parent.onError("Document scanner could not complete: \(error.localizedDescription)")
        }
    }
}
#endif
