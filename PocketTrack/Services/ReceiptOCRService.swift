//
//  ReceiptOCRService.swift
//  PocketTrack
//
//  Performs 100% on-device OCR off the MainActor using Apple Vision (`VNRecognizeTextRequest`)
//  with ImageIO orientation normalization and memory-bounded downsampling.
//

import CoreGraphics
import Foundation
import ImageIO
import Vision

/// Off-main-actor on-device OCR service for physical receipts, bill photos, and UPI screenshots.
nonisolated enum ReceiptOCRService {
    enum OCRError: LocalizedError, Equatable {
        case invalidImage
        case noTextRecognized
        case recognitionFailed
        case cancelled

        var errorDescription: String? {
            switch self {
            case .invalidImage:
                return "Unable to read the selected receipt image. Try capturing or selecting another photo."
            case .noTextRecognized:
                return "No readable text was detected on this image. You can retake the photo or enter details manually."
            case .recognitionFailed:
                return "On-device text recognition could not process this image. Please try again or enter manually."
            case .cancelled:
                return "Receipt scan was cancelled."
            }
        }
    }

    /// Downsamples oversized camera photos to at most 2400px on the long edge while preserving
    /// EXIF orientation and crisp small-font legibility for Vision OCR.
    private static let maxOCRPixelDimension = 2400

    static func recognizeText(from imageData: Data) async throws -> OCRRecognitionOutput {
        try Task.checkCancellation()

        return try await Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let startTime = CFAbsoluteTimeGetCurrent()

            let cgImage = try makeOrientedCGImage(from: imageData)
            try Task.checkCancellation()

            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true

            let preferredLanguages = ["en-IN", "en-US", "en-GB"]
            if let supported = try? request.supportedRecognitionLanguages() {
                let matching = preferredLanguages.filter { supported.contains($0) }
                if !matching.isEmpty {
                    request.recognitionLanguages = matching
                } else if let firstEnglish = supported.first(where: { $0.hasPrefix("en") }) {
                    request.recognitionLanguages = [firstEnglish]
                }
            }

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try await withTaskCancellationHandler {
                    try handler.perform([request])
                } onCancel: {
                    request.cancel()
                }
            } catch is CancellationError {
                throw OCRError.cancelled
            } catch {
                if Task.isCancelled {
                    throw OCRError.cancelled
                }
                throw OCRError.recognitionFailed
            }

            try Task.checkCancellation()

            let rawResults = request.results ?? []
            var observations: [OCRTextObservation] = []
            observations.reserveCapacity(rawResults.count)

            var confidenceSum: Float = 0

            for item in rawResults {
                guard let candidate = item.topCandidates(1).first else { continue }
                let trimmed = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }

                confidenceSum += candidate.confidence
                observations.append(
                    OCRTextObservation(
                        text: trimmed,
                        confidence: candidate.confidence,
                        boundingBox: item.boundingBox
                    )
                )
            }

            guard !observations.isEmpty else {
                throw OCRError.noTextRecognized
            }

            // Sort top-to-bottom (Vision coordinates use bottom-left origin) then left-to-right.
            let sorted = observations.sorted { lhs, rhs in
                let yTolerance = max(0.012, min(lhs.boundingBox.height, rhs.boundingBox.height) * 0.55)
                if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > yTolerance {
                    return lhs.boundingBox.midY > rhs.boundingBox.midY
                }
                return lhs.boundingBox.minX < rhs.boundingBox.minX
            }

            let lines = ReceiptParser.reconstructVisualLines(from: sorted)
            let fullText = lines.joined(separator: "\n")
            let avgConfidence = confidenceSum / Float(sorted.count)
            let elapsed = CFAbsoluteTimeGetCurrent() - startTime

            return OCRRecognitionOutput(
                observations: sorted,
                fullText: fullText,
                averageConfidence: avgConfidence,
                recognizedLanguages: request.recognitionLanguages,
                durationSeconds: elapsed
            )
        }.value
    }

    private static func makeOrientedCGImage(from data: Data) throws -> CGImage {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            throw OCRError.invalidImage
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxOCRPixelDimension
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                ?? CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw OCRError.invalidImage
        }

        return cgImage
    }
}
