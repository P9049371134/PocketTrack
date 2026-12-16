//
//  ActivityShareSheet.swift
//  PocketTrack
//

import SwiftUI
import UIKit

/// Native Apple Share Sheet (`UIActivityViewController`) wrapper for exporting generated backup and CSV files.
struct ActivityShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]
    var onComplete: ((Bool) -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        controller.completionWithItemsHandler = { _, completed, _, _ in
            onComplete?(completed)
        }
        return controller
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
