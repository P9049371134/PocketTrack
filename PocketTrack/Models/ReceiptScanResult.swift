//
//  ReceiptScanResult.swift
//  PocketTrack
//
//  Immutable value types for on-device OCR observations, parsed receipt fields,
//  category suggestions, duplicate warnings, and editable receipt drafts.
//

import CoreGraphics
import Foundation

/// Source from which a receipt image was acquired.
nonisolated enum ReceiptInputSource: String, Sendable, Equatable {
    case documentCamera
    case camera
    case photoLibrary
    case existingAttachment

    var displayName: String {
        switch self {
        case .documentCamera: return "Document Scanner"
        case .camera: return "Camera"
        case .photoLibrary: return "Photo Library"
        case .existingAttachment: return "Attached Receipt"
        }
    }
}

/// Heuristic reliability tier for parsed financial fields (distinct from Vision OCR character confidence).
nonisolated enum ExtractionReliability: String, Sendable, Equatable {
    case high
    case medium
    case low
    case ambiguous
    case missing

    var badgeTitle: String {
        switch self {
        case .high: return "Extracted"
        case .medium: return "Suggested"
        case .low: return "Needs Review"
        case .ambiguous: return "Choose Value"
        case .missing: return "Missing"
        }
    }
}

/// Single Vision OCR observation preserving normalized bounding box coordinates.
nonisolated struct OCRTextObservation: Identifiable, Sendable, Equatable {
    let id: UUID
    let text: String
    let confidence: Float
    let boundingBox: CGRect

    init(
        id: UUID = UUID(),
        text: String,
        confidence: Float,
        boundingBox: CGRect
    ) {
        self.id = id
        self.text = text
        self.confidence = confidence
        self.boundingBox = boundingBox
    }
}

/// Complete output from an on-device `ReceiptOCRService` run.
nonisolated struct OCRRecognitionOutput: Sendable, Equatable {
    let observations: [OCRTextObservation]
    let fullText: String
    let averageConfidence: Float
    let recognizedLanguages: [String]
    let durationSeconds: TimeInterval
}

/// Candidate monetary total ranked by label, proximity, and arithmetic checks.
nonisolated struct AmountCandidate: Identifiable, Sendable, Equatable {
    let id: UUID
    let amount: Decimal
    let label: String?
    let sourceLine: String
    let score: Int
    let reliability: ExtractionReliability

    init(
        id: UUID = UUID(),
        amount: Decimal,
        label: String? = nil,
        sourceLine: String,
        score: Int,
        reliability: ExtractionReliability
    ) {
        self.id = id
        self.amount = amount
        self.label = label
        self.sourceLine = sourceLine
        self.score = score
        self.reliability = reliability
    }
}

/// Candidate date/time extracted from receipt text.
nonisolated struct DateCandidate: Identifiable, Sendable, Equatable {
    let id: UUID
    let date: Date
    let hasExplicitTime: Bool
    let sourceText: String
    let isAmbiguous: Bool
    let isFutureDate: Bool

    init(
        id: UUID = UUID(),
        date: Date,
        hasExplicitTime: Bool,
        sourceText: String,
        isAmbiguous: Bool = false,
        isFutureDate: Bool = false
    ) {
        self.id = id
        self.date = date
        self.hasExplicitTime = hasExplicitTime
        self.sourceText = sourceText
        self.isAmbiguous = isAmbiguous
        self.isFutureDate = isFutureDate
    }
}

/// Payment status detected on UPI screenshots or payment slips.
nonisolated enum ReceiptPaymentStatus: String, Sendable, Equatable {
    case normal
    case upiSuccess
    case failed
    case pending
    case refund
    case incomingReceived

    var blocksStandardExpense: Bool {
        switch self {
        case .failed, .pending, .refund, .incomingReceived:
            return true
        case .normal, .upiSuccess:
            return false
        }
    }
}

/// Payment rail indicator inferred from explicit receipt text.
nonisolated enum DetectedPaymentIndicator: Sendable, Equatable {
    case supported(PaymentMethod, sourceText: String)
    case unsupported(label: String, sourceText: String)
    case unknown
}

/// Generic wrapper pairing a parsed value with heuristic reliability and supporting line text.
nonisolated struct ExtractedField<Value: Sendable & Equatable>: Sendable, Equatable {
    let value: Value?
    let reliability: ExtractionReliability
    let sourceText: String?
    let detail: String?

    init(
        value: Value?,
        reliability: ExtractionReliability,
        sourceText: String? = nil,
        detail: String? = nil
    ) {
        self.value = value
        self.reliability = reliability
        self.sourceText = sourceText
        self.detail = detail
    }
}

/// Structured result produced by `ReceiptParser`.
nonisolated struct ReceiptParseResult: Sendable, Equatable {
    let amount: ExtractedField<Decimal>
    let amountCandidates: [AmountCandidate]
    let merchant: ExtractedField<String>
    let date: ExtractedField<Date>
    let hasExplicitTime: Bool
    let dateCandidates: [DateCandidate]
    let paymentIndicator: DetectedPaymentIndicator
    let paymentStatus: ReceiptPaymentStatus
    let isUPIScreenshot: Bool
    let upiAppBrand: String?
    let invoiceNumber: String?
    let warnings: [String]
}

/// Active expense-compatible category suggestion ranked by `ReceiptCategorySuggestionService`.
nonisolated struct CategorySuggestion: Identifiable, Sendable, Equatable {
    let categoryID: UUID
    let categoryName: String
    let iconName: String
    let colorHex: String
    let reason: String
    let score: Int

    var id: UUID { categoryID }
}

/// Primary + alternative category suggestions using only active compatible categories.
nonisolated struct CategorySuggestionResult: Sendable, Equatable {
    let primary: CategorySuggestion?
    let alternatives: [CategorySuggestion]
}

/// Potential duplicate personal expense matched before saving a scanned receipt.
nonisolated struct DuplicateExpenseMatch: Identifiable, Sendable, Equatable {
    let id: UUID
    let amount: Decimal
    let note: String
    let date: Date
    let categoryName: String?
}

/// Reviewed editable draft handed off to `TransactionFormView` for final user confirmation.
nonisolated struct ReceiptExpenseDraft: Identifiable, Sendable, Equatable {
    let id: UUID
    let amount: Decimal?
    let note: String
    let date: Date
    let paymentMethod: PaymentMethod?
    let categoryID: UUID?
    let receiptImageData: Data?
    let warnings: [String]

    init(
        id: UUID = UUID(),
        amount: Decimal?,
        note: String,
        date: Date,
        paymentMethod: PaymentMethod?,
        categoryID: UUID?,
        receiptImageData: Data?,
        warnings: [String] = []
    ) {
        self.id = id
        self.amount = amount
        self.note = note
        self.date = date
        self.paymentMethod = paymentMethod
        self.categoryID = categoryID
        self.receiptImageData = receiptImageData
        self.warnings = warnings
    }
}
