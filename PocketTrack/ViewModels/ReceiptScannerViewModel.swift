//
//  ReceiptScannerViewModel.swift
//  PocketTrack
//
//  Coordinates on-device receipt image selection, multi-page picking,
//  off-main-actor Vision OCR, structured parsing, active category suggestions,
//  cancellation, stale-result protection, and draft handoff.
//

import Foundation
import Observation
import SwiftData

@Observable
final class ReceiptScannerViewModel {
    enum ProcessingStage: Equatable {
        case idle
        case readingReceipt
        case extractingDetails
        case preparingDraft
        case completed
        case manualFallback
        case failed

        var statusMessage: String? {
            switch self {
            case .readingReceipt: return "Reading receipt..."
            case .extractingDetails: return "Extracting transaction details..."
            case .preparingDraft: return "Preparing expense draft..."
            case .idle, .completed, .manualFallback, .failed: return nil
            }
        }

        var isProcessing: Bool {
            switch self {
            case .readingReceipt, .extractingDetails, .preparingDraft:
                return true
            case .idle, .completed, .manualFallback, .failed:
                return false
            }
        }
    }

    // MARK: - Input & OCR State

    var inputSource: ReceiptInputSource?
    private(set) var pageImagesData: [Data] = []
    var selectedPageIndex: Int = 0
    private(set) var processingStage: ProcessingStage = .idle
    private(set) var ocrOutput: OCRRecognitionOutput?
    private(set) var parseResult: ReceiptParseResult?
    private(set) var categorySuggestion: CategorySuggestionResult?
    var errorMessage: String?
    var validationMessage: String?

    // MARK: - Editable Draft Fields

    var amountText: String = "" {
        didSet {
            let sanitized = DecimalAmountParser.sanitizeInput(amountText)
            if sanitized != amountText {
                amountText = sanitized
            }
            if hasAttemptedProceed {
                validateDraft()
            } else {
                validationMessage = nil
            }
        }
    }
    var merchant: String = ""
    var additionalNote: String = ""
    var date: Date = .now
    var hasDetectedReceiptDate: Bool = false
    var selectedCategory: Category?
    var selectedPaymentMethod: PaymentMethod? {
        didSet {
            if hasAttemptedProceed {
                validateDraft()
            }
        }
    }
    var hasAcknowledgedBlockedStatus: Bool = false {
        didSet {
            if hasAttemptedProceed {
                validateDraft()
            }
        }
    }

    private var activeTask: Task<Void, Never>?
    private var activeScanID = UUID()
    private var lastOCRPageSignature: Int?
    private var hasAttemptedProceed = false

    var currentReceiptData: Data? {
        guard pageImagesData.indices.contains(selectedPageIndex) else { return nil }
        return pageImagesData[selectedPageIndex]
    }

    var hasPages: Bool {
        !pageImagesData.isEmpty
    }

    var isShowingReview: Bool {
        processingStage == .completed || processingStage == .manualFallback
    }

    var parsedAmount: Decimal? {
        if case .success(let decimal) = DecimalAmountParser.parse(amountText) {
            return decimal
        }
        return nil
    }

    var isBlockedPaymentStatus: Bool {
        parseResult?.paymentStatus.blocksStandardExpense ?? false
    }

    var allReviewWarnings: [String] {
        var combined = parseResult?.warnings ?? []
        if processingStage == .manualFallback, let errorMessage {
            combined.insert(errorMessage, at: 0)
        }
        return combined
    }

    // MARK: - Lifecycle & Cancellation

    func cancelProcessing() {
        activeTask?.cancel()
        activeTask = nil
        activeScanID = UUID()
        if processingStage.isProcessing {
            processingStage = pageImagesData.isEmpty ? .idle : .manualFallback
        }
    }

    func resetForNewScan() {
        cancelProcessing()
        pageImagesData = []
        selectedPageIndex = 0
        inputSource = nil
        ocrOutput = nil
        parseResult = nil
        categorySuggestion = nil
        errorMessage = nil
        validationMessage = nil
        lastOCRPageSignature = nil
        hasAttemptedProceed = false
        amountText = ""
        merchant = ""
        additionalNote = ""
        date = .now
        hasDetectedReceiptDate = false
        selectedCategory = nil
        selectedPaymentMethod = nil
        hasAcknowledgedBlockedStatus = false
        processingStage = .idle
    }

    // MARK: - Image Ingestion & OCR Execution

    func startScan(
        pages: [Data],
        source: ReceiptInputSource,
        categories: [Category],
        in context: ModelContext
    ) {
        let validPages = pages.filter { AttachmentStorageService.isValidImageData($0) }
        guard !validPages.isEmpty else {
            errorMessage = "The selected image could not be read as a valid receipt photo."
            processingStage = .failed
            return
        }

        cancelProcessing()
        inputSource = source
        pageImagesData = validPages
        selectedPageIndex = 0
        lastOCRPageSignature = nil
        errorMessage = nil
        validationMessage = nil
        hasAttemptedProceed = false

        runOCROnCurrentPage(categories: categories, in: context)
    }

    func selectPage(
        at index: Int,
        categories: [Category],
        in context: ModelContext
    ) {
        guard pageImagesData.indices.contains(index), index != selectedPageIndex else { return }
        cancelProcessing()
        selectedPageIndex = index
        lastOCRPageSignature = nil
        runOCROnCurrentPage(categories: categories, in: context)
    }

    func retryCurrentPage(categories: [Category], in context: ModelContext) {
        guard currentReceiptData != nil else { return }
        lastOCRPageSignature = nil
        runOCROnCurrentPage(categories: categories, in: context)
    }

    func enterManualFallback(categories: [Category]) {
        cancelProcessing()
        processingStage = .manualFallback
        ocrOutput = nil
        parseResult = nil
        categorySuggestion = nil
        selectedPaymentMethod = nil
        hasDetectedReceiptDate = false
        date = .now
        if selectedCategory == nil {
            selectedCategory = activeExpenseCategories(from: categories).first
        }
    }

    private func runOCROnCurrentPage(categories: [Category], in context: ModelContext) {
        guard let imageData = currentReceiptData else {
            processingStage = .failed
            errorMessage = "No receipt image available to scan."
            return
        }

        let signature = imageData.hashValue ^ selectedPageIndex
        if signature == lastOCRPageSignature, ocrOutput != nil, parseResult != nil {
            processingStage = .completed
            return
        }

        let scanID = UUID()
        activeScanID = scanID
        errorMessage = nil
        validationMessage = nil
        processingStage = .readingReceipt

        let activeCategoriesSnapshot = activeExpenseCategories(from: categories)
        let recentHistory = ReceiptCategorySuggestionService.fetchRecentPersonalExpenses(in: context)

        activeTask = Task { [weak self] in
            guard let self else { return }

            do {
                let recognition = try await ReceiptOCRService.recognizeText(from: imageData)
                guard !Task.isCancelled, self.activeScanID == scanID else { return }

                self.processingStage = .extractingDetails
                let parsed = await Task.detached(priority: .userInitiated) {
                    ReceiptParser.parse(ocrOutput: recognition)
                }.value
                guard !Task.isCancelled, self.activeScanID == scanID else { return }

                self.processingStage = .preparingDraft
                let suggestion = ReceiptCategorySuggestionService.suggestCategories(
                    merchant: parsed.merchant.value,
                    recognizedText: recognition.fullText,
                    categories: activeCategoriesSnapshot,
                    recentExpenseHistory: recentHistory
                )
                guard !Task.isCancelled, self.activeScanID == scanID else { return }

                self.lastOCRPageSignature = signature
                self.ocrOutput = recognition
                self.parseResult = parsed
                self.categorySuggestion = suggestion
                self.populateEditableDraft(
                    from: parsed,
                    suggestion: suggestion,
                    activeCategories: activeCategoriesSnapshot
                )
                self.processingStage = .completed
            } catch is CancellationError {
                return
            } catch let ocrError as ReceiptOCRService.OCRError {
                guard self.activeScanID == scanID else { return }
                if ocrError == .cancelled { return }
                self.errorMessage = ocrError.localizedDescription
                self.processingStage = .failed
            } catch {
                guard self.activeScanID == scanID else { return }
                self.errorMessage = "Unable to scan this receipt. You can retry or enter details manually."
                self.processingStage = .failed
            }
        }
    }

    private func populateEditableDraft(
        from parsed: ReceiptParseResult,
        suggestion: CategorySuggestionResult,
        activeCategories: [Category]
    ) {
        hasAcknowledgedBlockedStatus = false

        if parsed.paymentStatus.blocksStandardExpense {
            amountText = ""
        } else if let extractedAmount = parsed.amount.value {
            amountText = DecimalAmountParser.editableString(from: extractedAmount)
        } else {
            amountText = ""
        }

        merchant = parsed.merchant.value ?? ""
        additionalNote = ""

        if let detectedDate = parsed.date.value {
            date = detectedDate
            hasDetectedReceiptDate = true
        } else {
            date = .now
            hasDetectedReceiptDate = false
        }

        switch parsed.paymentIndicator {
        case .supported(let method, _):
            selectedPaymentMethod = method
        case .unsupported, .unknown:
            selectedPaymentMethod = nil
        }

        if let primaryID = suggestion.primary?.categoryID,
           let matched = activeCategories.first(where: { $0.id == primaryID }) {
            selectedCategory = matched
        } else {
            selectedCategory = nil
        }
    }

    // MARK: - Review Selection Helpers

    func applyAmountCandidate(_ candidate: AmountCandidate) {
        amountText = DecimalAmountParser.editableString(from: candidate.amount)
        validationMessage = nil
    }

    func applyDateCandidate(_ candidate: DateCandidate) {
        date = candidate.date
        hasDetectedReceiptDate = true
    }

    func applyCategorySuggestion(_ suggestion: CategorySuggestion, from categories: [Category]) {
        if let matched = activeExpenseCategories(from: categories).first(where: { $0.id == suggestion.categoryID }) {
            selectedCategory = matched
        }
    }

    func activeExpenseCategories(from allCategories: [Category]) -> [Category] {
        allCategories
            .filter { !$0.isArchived && ($0.kind == .expense || $0.kind == .both) }
            .sorted { $0.sortOrder < $1.sortOrder }
    }

    @discardableResult
    func validateDraft() -> Decimal? {
        if isBlockedPaymentStatus && !hasAcknowledgedBlockedStatus {
            validationMessage = "Confirm that this payment actually succeeded before preparing an expense."
            return nil
        }

        switch DecimalAmountParser.parse(amountText) {
        case .failure(let error):
            validationMessage = error.localizedDescription
            return nil
        case .success(let validAmount):
            guard selectedPaymentMethod != nil else {
                validationMessage = "Select a supported payment method (UPI or Cash) before continuing."
                return nil
            }
            validationMessage = nil
            return validAmount
        }
    }

    func confirmAndBuildDraft() -> ReceiptExpenseDraft? {
        hasAttemptedProceed = true
        guard let validAmount = validateDraft() else {
            return nil
        }

        let cleanMerchant = merchant.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanExtraNote = additionalNote.trimmingCharacters(in: .whitespacesAndNewlines)
        let combinedNote: String
        switch (cleanMerchant.isEmpty, cleanExtraNote.isEmpty) {
        case (false, false):
            combinedNote = "\(cleanMerchant) — \(cleanExtraNote)"
        case (false, true):
            combinedNote = cleanMerchant
        case (true, false):
            combinedNote = cleanExtraNote
        case (true, true):
            combinedNote = ""
        }

        return ReceiptExpenseDraft(
            amount: validAmount,
            note: combinedNote,
            date: date,
            paymentMethod: selectedPaymentMethod,
            categoryID: selectedCategory?.id,
            receiptImageData: currentReceiptData,
            warnings: allReviewWarnings
        )
    }
}
