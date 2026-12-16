//
//  ReceiptOCRTests.swift
//  PocketTrackTests
//
//  End-to-end on-device Vision OCR execution tests using synthetic rendered receipt images.
//

import Foundation
import Testing
import UIKit
@testable import PocketTrack

struct ReceiptOCRTests {
    private func renderSyntheticReceiptImageData(lines: [String]) throws -> Data {
        let width: CGFloat = 900
        let height: CGFloat = max(480, CGFloat(lines.count) * 64 + 100)
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: width, height: height))

        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

            let attrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.monospacedSystemFont(ofSize: 30, weight: .semibold),
                .foregroundColor: UIColor.black
            ]

            for (idx, line) in lines.enumerated() {
                let y = 40 + CGFloat(idx) * 56
                line.draw(at: CGPoint(x: 48, y: y), withAttributes: attrs)
            }
        }

        return try #require(image.jpegData(compressionQuality: 0.92))
    }

    @Test func visionOCRRecognizesSyntheticIndianReceiptAndParsesTotal() async throws {
        let imageData = try renderSyntheticReceiptImageData(lines: [
            "TEST CAFE BISTRO",
            "Date: 09/12/2026",
            "Food: 350.00",
            "CGST: 8.75",
            "SGST: 8.75",
            "Grand Total: Rs. 367.50",
            "Paid via UPI"
        ])

        let ocrOutput = try await ReceiptOCRService.recognizeText(from: imageData)
        #expect(!ocrOutput.observations.isEmpty)
        #expect(ocrOutput.averageConfidence > 0.3)
        #expect(ocrOutput.durationSeconds >= 0)

        let parsed = ReceiptParser.parse(ocrOutput: ocrOutput)
        #expect(parsed.amount.value == Decimal(string: "367.50"))
        #expect(parsed.merchant.value?.localizedCaseInsensitiveContains("TEST CAFE") == true)
        if case .supported(let method, _) = parsed.paymentIndicator {
            #expect(method == .upi)
        } else {
            Issue.record("Expected UPI payment method from synthetic OCR image")
        }
    }

    @Test func visionOCRRejectsInvalidImageBytesCleanly() async {
        let invalidData = Data("not-an-image".utf8)
        await #expect(throws: ReceiptOCRService.OCRError.invalidImage) {
            _ = try await ReceiptOCRService.recognizeText(from: invalidData)
        }
    }
}
