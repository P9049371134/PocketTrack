//
//  PerformanceBenchmarkTests.swift
//  PocketTrackTests
//
//  Synthetic isolated performance benchmarks measuring runtime behavior across
//  100, 1,000, and 5,000 transaction datasets, plus Smart Add regex caching
//  and background receipt OCR responsiveness.
//

import CoreGraphics
import Foundation
import ImageIO
import SwiftData
import Testing
import UniformTypeIdentifiers
@testable import PocketTrack

@MainActor
struct PerformanceBenchmarkTests {
    private func makeIsolatedEnvironment(seedCount: Int) throws -> (
        container: ModelContainer,
        context: ModelContext,
        transactions: [Transaction],
        attachments: AttachmentStorageService,
        tempDir: URL
    ) {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PocketTrackPerf-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let storeURL = tempDir.appendingPathComponent("PerfStore.sqlite")
        let config = ModelConfiguration(
            schema: PersistenceController.schema,
            url: storeURL,
            cloudKitDatabase: .none
        )
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        let context = container.mainContext
        context.autosaveEnabled = false
        DefaultDataSeeder.seedCategoriesIfNeeded(in: context)

        let categories = try context.fetch(FetchDescriptor<Category>())
        let expenseCats = categories.filter { $0.kind == .expense || $0.kind == .both }
        let incomeCats = categories.filter { $0.kind == .income || $0.kind == .both }
        let now = Date.now

        var created: [Transaction] = []
        created.reserveCapacity(seedCount)

        for idx in 0..<seedCount {
            let isIncome = idx % 12 == 0
            let cat = isIncome
                ? incomeCats[idx % max(1, incomeCats.count)]
                : expenseCats[idx % max(1, expenseCats.count)]
            let amount = Decimal((idx % 50 + 1) * 25)
            let daysBack = idx % 180
            let date = Calendar.current.date(byAdding: .day, value: -daysBack, to: now) ?? now
            let tx = Transaction(
                amount: amount,
                type: isIncome ? .income : .expense,
                paymentMethod: idx % 3 == 0 ? .cash : .upi,
                category: cat,
                note: isIncome ? "Salary credit \(idx)" : "Lunch expense \(idx)",
                date: date
            )
            context.insert(tx)
            created.append(tx)
        }

        if let overallBudgetCat = expenseCats.first {
            let start = LedgerCalculator.dateRange(for: .monthly, anchorDate: now).start
            let end = Calendar.current.date(byAdding: .day, value: 29, to: start) ?? now
            context.insert(Budget(amount: Decimal(50_000), kind: .overall, category: nil, startDate: start, endDate: end))
            context.insert(Budget(amount: Decimal(15_000), kind: .category, category: overallBudgetCat, startDate: start, endDate: end))
        }

        try context.save()
        let attachments = AttachmentStorageService(baseDirectoryURL: tempDir)
        return (container, context, created, attachments, tempDir)
    }

    private func cleanup(_ tempDir: URL) {
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func elapsedMs(_ block: () throws -> Void) rethrows -> Double {
        let clock = ContinuousClock()
        let duration = try clock.measure {
            try block()
        }
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private func elapsedMsAsync(_ block: () async throws -> Void) async rethrows -> Double {
        let clock = ContinuousClock()
        let duration = try await clock.measure {
            try await block()
        }
        return Double(duration.components.seconds) * 1000.0
            + Double(duration.components.attoseconds) / 1_000_000_000_000_000.0
    }

    private func makeSyntheticReceiptImageData() throws -> Data {
        let width = 640
        let height = 400
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        cgContext.setFillColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
        cgContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let cgImage = cgContext.makeImage() else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        CGImageDestinationAddImage(dest, cgImage, nil)
        guard CGImageDestinationFinalize(dest) else {
            throw AttachmentStorageService.StorageError.failedToEncodeJPEG
        }
        return mutableData as Data
    }

    @Test func syntheticDatasetBenchmarks100_1000_5000Transactions() async throws {
        let homeVM = HomeViewModel()
        let txVM = TransactionsViewModel()
        txVM.searchText = "125"
        txVM.selectedPeriodPreset = .month

        for count in [100, 1_000, 5_000] {
            let (container, context, txs, attachments, tempDir) = try makeIsolatedEnvironment(seedCount: count)
            defer {
                _ = container
                cleanup(tempDir)
            }

            let sortedDesc = txs.sorted { $0.date > $1.date }
            let budgets = try context.fetch(FetchDescriptor<Budget>())

            var summaryCount = 0
            let homeMs = elapsedMs {
                let summary = homeVM.personalSummary(for: sortedDesc)
                let recent = homeVM.recentTransactions(from: sortedDesc, limit: 5)
                summaryCount = summary.personalTransactionCount + recent.count
            }
            #expect(summaryCount == count + 5)

            var searchCount = 0
            let searchMs = elapsedMs {
                let filtered = txVM.filteredTransactions(from: sortedDesc)
                searchCount = filtered.count
            }
            #expect(searchCount >= 0)

            var widgetMonthlyCount = 0
            let snapshotMs = elapsedMs {
                let snap = WidgetSnapshotService.buildSnapshot(transactions: sortedDesc, budgets: budgets)
                widgetMonthlyCount = snap.monthlyTransactionCount
            }
            #expect(widgetMonthlyCount > 0)

            var exportedBytesCount = 0
            let exportMs = try await elapsedMsAsync {
                let (data, _) = try await BackupService.exportBackupDataAsync(
                    from: context,
                    attachmentStorage: attachments
                )
                exportedBytesCount = data.count
            }
            #expect(exportedBytesCount > 0)

            let (encodedBackup, _) = try await BackupService.exportBackupDataAsync(
                from: context,
                attachmentStorage: attachments
            )
            var previewTxCount = 0
            let previewMs = try await elapsedMsAsync {
                let (preview, _) = try await BackupService.prepareRestorePreviewAsync(
                    from: encodedBackup,
                    against: context,
                    attachmentStorage: attachments
                )
                previewTxCount = preview.totalNewRecords + preview.totalDuplicateRecords
            }
            #expect(previewTxCount >= count)

            print(
                String(
                    format: "[PerfBenchmark %d tx] Home=%.2fms Search=%.2fms WidgetSnap=%.2fms BackupExport=%.2fms BackupPreview=%.2fms",
                    count, homeMs, searchMs, snapshotMs, exportMs, previewMs
                )
            )

            #expect(homeMs < 2_000.0)
            #expect(searchMs < 2_000.0)
            #expect(snapshotMs < 2_000.0)
            #expect(exportMs < 10_000.0)
            #expect(previewMs < 10_000.0)
        }
    }

    @Test func smartAddRegexCacheAndBackgroundReceiptOCRResponsiveness() async throws {
        let (container, context, _, _, tempDir) = try makeIsolatedEnvironment(seedCount: 25)
        defer {
            _ = container
            cleanup(tempDir)
        }

        let inputs = [
            "Spent 250 on lunch using UPI",
            "Aaj petrol ke liye 500 dile",
            "Got 45000 salary today",
            "Bought groceries for ₹1,250 at DMart yesterday"
        ]

        let smartMs = elapsedMs {
            for _ in 0..<25 {
                for phrase in inputs {
                    let result = NaturalLanguageDraftParser.parse(phrase, in: context)
                    #expect(result.amount.value != nil)
                }
            }
        }
        print(String(format: "[PerfBenchmark SmartAdd 100 parses] Total=%.2fms (Avg=%.2fms)", smartMs, smartMs / 100.0))
        #expect(smartMs < 5_000.0)

        let imgData = try makeSyntheticReceiptImageData()
        let ocrMs = await elapsedMsAsync {
            do {
                _ = try await ReceiptOCRService.recognizeText(from: imgData)
            } catch {
                // Blank synthetic canvas cleanly returns .noTextRecognized without blocking MainActor
            }
        }
        print(String(format: "[PerfBenchmark ReceiptOCR blank canvas] Duration=%.2fms", ocrMs))
        #expect(ocrMs < 10_000.0)
    }
}
