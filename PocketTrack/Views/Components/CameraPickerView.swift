//
//  CameraPickerView.swift
//  PocketTrack
//

import AVFoundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// On-demand camera availability & permission helper keeping camera access strictly optional.
@MainActor
enum CameraAccessHelper {
    enum CameraAvailabilityError: LocalizedError, Equatable {
        case hardwareUnavailable
        case permissionDenied

        var errorDescription: String? {
            switch self {
            case .hardwareUnavailable:
                return "Camera is not available on this device. You can still choose a photo from your library."
            case .permissionDenied:
                return "Camera access is denied. Enable Camera access for PocketTrack in iOS Settings to take bill photos."
            }
        }
    }

    static var isCameraHardwareAvailable: Bool {
        #if canImport(UIKit)
        UIImagePickerController.isSourceTypeAvailable(.camera)
        #else
        false
        #endif
    }

    static func requestCameraAccessIfNeeded() async -> Result<Void, CameraAvailabilityError> {
        guard isCameraHardwareAvailable else {
            return .failure(.hardwareUnavailable)
        }

        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            return .success(())
        case .notDetermined:
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            return granted ? .success(()) : .failure(.permissionDenied)
        case .denied, .restricted:
            return .failure(.permissionDenied)
        @unknown default:
            return .failure(.permissionDenied)
        }
    }
}

#if canImport(UIKit)
/// Native iPhone camera capture sheet returning compressed JPEG `Data` without keeping temporary files.
struct CameraPickerView: UIViewControllerRepresentable {
    let onImageCaptured: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.cameraCaptureMode = .photo
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        private let parent: CameraPickerView

        init(parent: CameraPickerView) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let data = image.jpegData(compressionQuality: 0.9) {
                parent.onImageCaptured(data)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}
#endif
