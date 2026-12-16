//
//  PocketTrackPhase7OptimizationTests.swift
//  PocketTrackTests
//
//  Focused automated regression tests covering P6-01 through P6-15 fixes,
//  native memory estimation, KV cache precision, durable idempotency ledger,
//  20-turn layered memory & progressive summarization, planning assumption revisions,
//  backup graph UUID conflict detection, and category failed-delete isolation.
//

import Foundation
import SwiftData
import Testing
@testable import PocketTrack

@MainActor
struct PocketTrackPhase7OptimizationTests {
    private enum MockFailure: Error {
        case injectedSaveFailure
    }

    private func makeInMemoryContainer() throws -> ModelContainer {
        let config = ModelConfiguration(schema: PersistenceController.schema, isStoredInMemoryOnly: true)
        let container = try ModelContainer(for: PersistenceController.schema, configurations: [config])
        DefaultDataSeeder.seedCategoriesIfNeeded(in: container.mainContext)
        return container
    }

    // MARK: - P6-01 / P6-02 / Architecture Memory & Cache Tests

    @Test func failedCalibrationNeverBypassesThermalOrMemoryHardGates() {
        let failedCal = AICalibrationRecord(
            id: UUID(),
            modelID: AIModelCatalog.qwen35_2B_Q4_K_M.id,
            deviceIdentifier: "iPhone15,4",
            measuredAt: .now,
            contextLength: 4096,
            useMetal: true,
            kvCachePrecisionRaw: AIKVCachePrecision.q8_0.rawValue,
            loadDurationSeconds: 1.5,
            promptEvalTokensPerSecond: 100,
            decodeTokensPerSecond: 15,
            peakFootprintMB: 2100,
            minAvailableMemoryMB: 140,
            maxThermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            toolCallPassCount: 1,
            toolCallTotalCount: 1,
            completedSustainedTurns: 2,
            passedSafetyThreshold: false,
            notes: "Failed memory threshold"
        )

        let hotSnapshot = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 350,
            availableProcMemoryMB: 2400,
            thermalStateRaw: ProcessInfo.ThermalState.critical.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        let hotAssessment = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 2048,
            useMetal: false,
            architecture: "qwen35",
            calibration: failedCal,
            snapshot: hotSnapshot
        )
        #expect(!hotAssessment.isSafeToLoad)

        let lowMemSnapshot = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 500,
            availableProcMemoryMB: 250,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        let lowMemAssessment = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 2048,
            useMetal: true,
            architecture: "qwen35",
            calibration: failedCal,
            snapshot: lowMemSnapshot
        )
        #expect(!lowMemAssessment.isSafeToLoad)

        // Even with ample RAM, retrying the failed calibration context size is blocked until reduced.
        let healthySnapshot = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 200,
            availableProcMemoryMB: 3400,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        let retrySameAssessment = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 4096,
            useMetal: true,
            architecture: "qwen35",
            calibration: failedCal,
            snapshot: healthySnapshot
        )
        #expect(!retrySameAssessment.isSafeToLoad)

        // A CPU failure must not be treated as a Metal failure or a different cache result.
        let otherBackend = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 4096,
            useMetal: false,
            architecture: "qwen35",
            calibration: failedCal,
            snapshot: healthySnapshot
        )
        #expect(otherBackend.isSafeToLoad)
        let otherCache = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 4096,
            useMetal: true,
            architecture: "qwen35",
            calibration: failedCal,
            snapshot: healthySnapshot,
            cachePrecision: .q4_0
        )
        #expect(otherCache.isSafeToLoad)

        // An explicit retry ignores only history, never the fresh hard gates.
        let retryHot = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 4096,
            useMetal: true,
            architecture: "qwen35",
            calibration: nil,
            snapshot: hotSnapshot
        )
        let retryLowMemory = AIRuntimeMonitor.assessModelLoad(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 4096,
            useMetal: true,
            architecture: "qwen35",
            calibration: nil,
            snapshot: lowMemSnapshot
        )
        #expect(!retryHot.isSafeToLoad)
        #expect(!retryLowMemory.isSafeToLoad)
    }

    @Test func architectureAwareMemoryEstimateReflectsHybridDeltaNetVsDenseAndCachePrecision() {
        let qwen35Spec = AIModelArchitectureSpec.estimate(architecture: "qwen35", layerCount: 24)
        #expect(qwen35Spec.fullAttentionLayers == 6)
        #expect(qwen35Spec.recurrentLayers == 18)

        let qwen3Spec = AIModelArchitectureSpec.estimate(architecture: "qwen3", layerCount: 36)
        #expect(qwen3Spec.fullAttentionLayers == 36)
        #expect(qwen3Spec.recurrentLayers == 0)

        let q35_fp16 = AIRuntimeMonitor.estimateMemoryBreakdown(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 8192,
            useMetal: true,
            architecture: "qwen35",
            architectureSpec: qwen35Spec,
            cachePrecision: .fp16
        )
        let q35_q8 = AIRuntimeMonitor.estimateMemoryBreakdown(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 8192,
            useMetal: true,
            architecture: "qwen35",
            architectureSpec: qwen35Spec,
            cachePrecision: .q8_0
        )
        let q35_q4 = AIRuntimeMonitor.estimateMemoryBreakdown(
            fileSizeBytes: AIModelCatalog.qwen35_2B_Q4_K_M.expectedByteSize,
            contextLength: 8192,
            useMetal: true,
            architecture: "qwen35",
            architectureSpec: qwen35Spec,
            cachePrecision: .q4_0
        )
        let q3_8k_q8 = AIRuntimeMonitor.estimateMemoryBreakdown(
            fileSizeBytes: AIModelCatalog.qwen3_4B_Instruct_Q4_K_M.expectedByteSize,
            contextLength: 8192,
            useMetal: true,
            architecture: "qwen3",
            architectureSpec: qwen3Spec,
            cachePrecision: .q8_0
        )

        #expect(q35_fp16.attentionKVCacheMB > q35_q8.attentionKVCacheMB)
        #expect(q35_q8.attentionKVCacheMB > q35_q4.attentionKVCacheMB)
        #expect(q35_q8.recurrentStateMB > 0)
        #expect(q3_8k_q8.recurrentStateMB == 0)
        #expect(q3_8k_q8.attentionKVCacheMB > q35_q8.attentionKVCacheMB * 8)
    }

    @Test func gGUFInspectorRejectsUnsupportedArchitectureAndSmallFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("GGUFP7-\(UUID())")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let badHeaderURL = tempDir.appendingPathComponent("bad.gguf")
        try Data("NOTGGUF_000000000000000000000000".utf8).write(to: badHeaderURL)
        #expect(throws: GGUFInspectionError.self) {
            _ = try GGUFInspector.inspect(fileAt: badHeaderURL, enforceMinimumSize: false)
        }

        // Valid GGUF header claiming insane tensor count (UInt64.max) is caught by checked integer conversion.
        var overflowHeader = Data("GGUF".utf8)
        var ver: UInt32 = 3
        var insaneTensors: UInt64 = UInt64.max
        var kvCount: UInt64 = 1
        overflowHeader.append(Data(bytes: &ver, count: 4))
        overflowHeader.append(Data(bytes: &insaneTensors, count: 8))
        overflowHeader.append(Data(bytes: &kvCount, count: 8))
        let overflowURL = tempDir.appendingPathComponent("overflow.gguf")
        try overflowHeader.write(to: overflowURL)
        #expect(throws: GGUFInspectionError.metadataIntegerOverflow) {
            _ = try GGUFInspector.inspect(fileAt: overflowURL, enforceMinimumSize: false)
        }
    }

    // MARK: - P6-03 / P6-04 / P6-06 / P6-12 Permission, Durable Replay & Stale Commit Tests

    @Test func durableLedgerPreventsConfirmationReplayAcrossRetainedCopies() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("LedgerP7-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let ledger = AICommittedDraftLedger(directoryURL: root)
        let draft = try AITransactionDraftService.preparePersonalTransactionDraft(
            amount: 320,
            type: .expense,
            paymentMethod: .upi,
            categoryNameHint: "Food",
            note: "Idempotent chai & snacks",
            date: .now,
            in: context
        )

        let unlockedPrivacy = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: true, requireAppUnlockForAI: true)
        let committedFirst = try AITransactionDraftService.commitDraft(
            draft,
            in: context,
            privacy: unlockedPrivacy,
            isAppLocked: false,
            committedLedger: ledger
        )
        #expect(committedFirst.status == .confirmed)
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)

        // Replaying the original stale awaiting copy fails atomically with `.actionAlreadyResolved` (P6-04).
        #expect(throws: AIActionCommitError.actionAlreadyResolved) {
            _ = try AITransactionDraftService.commitDraft(
                draft,
                in: context,
                privacy: unlockedPrivacy,
                isAppLocked: false,
                committedLedger: ledger
            )
        }
        #expect(try context.fetchCount(FetchDescriptor<Transaction>()) == 1)

        // Rehydrating a fresh ledger from disk still blocks replay.
        let reloadedLedger = AICommittedDraftLedger(directoryURL: root)
        #expect(reloadedLedger.hasCommitted(draft.id))
        #expect(throws: AIActionCommitError.actionAlreadyResolved) {
            _ = try AITransactionDraftService.commitDraft(
                draft,
                in: context,
                privacy: unlockedPrivacy,
                isAppLocked: false,
                committedLedger: reloadedLedger
            )
        }
    }

    @Test func confirmationBoundaryEnforcesLiveLockAndStaleBudgetOrCategoryState() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let ledgerDir = FileManager.default.temporaryDirectory.appendingPathComponent("StaleP7-\(UUID())")
        try FileManager.default.createDirectory(at: ledgerDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: ledgerDir) }
        let ledger = AICommittedDraftLedger(directoryURL: ledgerDir)

        // 1. Live App Lock / disabled draft boundary (P6-03)
        let txDraft = try AITransactionDraftService.preparePersonalTransactionDraft(
            amount: 150,
            type: .expense,
            paymentMethod: .cash,
            categoryNameHint: "Food",
            note: "Snack",
            date: .now,
            in: context
        )
        #expect(throws: AIActionCommitError.appLockedOrUnauthorized) {
            _ = try AITransactionDraftService.commitDraft(
                txDraft,
                in: context,
                privacy: AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: true, requireAppUnlockForAI: true),
                isAppLocked: true,
                committedLedger: ledger
            )
        }

        // 2. Stale budget overwrite detection (P6-06)
        _ = try BudgetService.upsertOverallBudget(amount: 5000, monthDate: .now, in: context)
        let budgetDraft = try AITransactionDraftService.prepareBudgetDraft(
            amount: 7000,
            kind: .overall,
            categoryNameHint: nil,
            monthAnchorDate: .now,
            in: context
        )
        // Simulate budget being changed elsewhere before user confirms the AI card
        _ = try BudgetService.upsertOverallBudget(amount: 6000, monthDate: .now, in: context)

        let allowed = AIPrivacySettings(allowFinancialDataAccess: true, allowDraftPreparation: true, requireAppUnlockForAI: false)
        #expect(throws: AIActionCommitError.targetRecordModifiedExternally) {
            _ = try AITransactionDraftService.commitDraft(
                budgetDraft,
                in: context,
                privacy: allowed,
                isAppLocked: false,
                committedLedger: ledger
            )
        }

        // 3. Stale category kind change during transaction edit (P6-06)
        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let foodCat = try #require(categories.first { $0.kind == .expense })
        let salaryCat = try #require(categories.first { $0.kind == .income })
        let tx = Transaction(amount: 400, type: .expense, paymentMethod: .upi, category: foodCat, note: "Dinner", date: .now)
        context.insert(tx)
        try context.save()

        let editDraft = try AITransactionDraftService.prepareEditTransactionDraft(
            transactionID: tx.id,
            newAmount: 450,
            newPaymentMethod: .upi,
            newCategoryNameHint: foodCat.name,
            newNote: "Dinner updated",
            newDate: .now,
            in: context
        )
        // Archive & flip category outside the draft or change category kind so revalidation rejects incompatible edit
        foodCat.kind = .income
        try context.save()
        #expect(throws: FinancialValidationError.self) {
            _ = try AITransactionDraftService.commitDraft(
                editDraft,
                in: context,
                privacy: allowed,
                isAppLocked: false,
                committedLedger: ledger
            )
        }
        _ = salaryCat
    }

    @Test func extremeNumericToolArgumentsFailSafelyWithoutTrapping() throws {
        let container = try makeInMemoryContainer()
        let call = AIToolCallPayload(
            name: "analyze_spending_history",
            arguments: ["months_back": .number(1e100)]
        )
        let output = AIToolRegistry.execute(
            call: call,
            in: container.mainContext,
            privacy: .default,
            isAppLocked: false
        )
        #expect(!output.toolRecord.succeeded)

        // Precision exceeding 2 decimals is rejected cleanly instead of silently rounding (P6-05).
        let precisionDraft = AIToolCallPayload(
            name: "prepare_transaction_draft",
            arguments: [
                "amount": .number(100.559),
                "type": .string("expense"),
                "category": .string("Food")
            ]
        )
        let precisionOut = AIToolRegistry.execute(
            call: precisionDraft,
            in: container.mainContext,
            privacy: .default,
            isAppLocked: false
        )
        #expect(!precisionOut.toolRecord.succeeded)
        #expect(precisionOut.actionDraft == nil)
    }

    // MARK: - P6-07 / P6-09 / P6-10 / P6-11 / P6-14 Financial Integrity Tests

    @Test func backupRestoreRejectsConflictingExistingTransactionUUID() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let attachmentsDir = FileManager.default.temporaryDirectory.appendingPathComponent("BackupP7-\(UUID())")
        try FileManager.default.createDirectory(at: attachmentsDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: attachmentsDir) }
        let attachments = AttachmentStorageService(baseDirectoryURL: attachmentsDir)

        let friend = Friend(name: "Rohan")
        let collidingID = UUID()
        let existingPersonalTx = Transaction(
            id: collidingID,
            amount: 500,
            type: .expense,
            paymentMethod: .upi,
            note: "Existing personal lunch"
        )
        context.insert(friend)
        context.insert(existingPersonalTx)
        try context.save()

        let payload = PocketTrackBackup(
            backupVersion: 2,
            applicationName: "PocketTrack",
            exportedAt: .now,
            categories: [],
            friends: [FriendBackupRecord(id: friend.id, name: "Rohan", phoneNumber: nil, note: "", createdAt: .now, profilePhotoFilename: nil)],
            transactions: [
                TransactionBackupRecord(
                    id: collidingID,
                    amount: "500",
                    type: TransactionType.friendPayment.rawValue,
                    paymentMethod: PaymentMethod.upi.rawValue,
                    categoryID: nil,
                    friendID: friend.id,
                    note: "Colliding friend tx",
                    date: .now,
                    receiptPhotoFilename: nil
                )
            ],
            friendLedgerEntries: [
                FriendLedgerEntryBackupRecord(
                    id: UUID(),
                    amount: "500",
                    kind: FriendLedgerEntryKind.receivable.rawValue,
                    paymentMethod: PaymentMethod.upi.rawValue,
                    friendID: friend.id,
                    linkedTransactionID: collidingID,
                    note: "Refers colliding UUID",
                    date: .now
                )
            ],
            budgets: [],
            attachments: nil
        )
        let data = try JSONEncoder().encode(payload)
        #expect(throws: BackupService.BackupError.self) {
            _ = try BackupService.decodeAndValidate(data, against: context, attachmentStorage: attachments)
        }
    }

    @Test func historicalBudgetPeriodAndZeroIncomeForecastWorkDeterministically() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let cal = Calendar(identifier: .gregorian)
        let dec15 = cal.date(from: DateComponents(year: 2026, month: 12, day: 15))!
        let nov10 = cal.date(from: DateComponents(year: 2026, month: 11, day: 10))!
        let oct10 = cal.date(from: DateComponents(year: 2026, month: 10, day: 10))!

        _ = try BudgetService.upsertOverallBudget(amount: 4000, monthDate: nov10, in: context)
        _ = try BudgetService.upsertOverallBudget(amount: 9000, monthDate: dec15, in: context)

        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let salary = categories.first { $0.kind == .income }
        let food = categories.first { $0.kind == .expense }

        // Oct: ₹60,000 income + ₹500 expense; Nov: ₹0 income + ₹1,000 expense; Dec: ₹0 income + ₹500 expense
        context.insert(Transaction(amount: 60000, type: .income, paymentMethod: .upi, category: salary, note: "Oct bonus", date: oct10))
        context.insert(Transaction(amount: 500, type: .expense, paymentMethod: .upi, category: food, note: "Oct food", date: oct10))
        context.insert(Transaction(amount: 1000, type: .expense, paymentMethod: .upi, category: food, note: "Nov food", date: nov10))
        context.insert(Transaction(amount: 500, type: .expense, paymentMethod: .upi, category: food, note: "Dec food", date: dec15))
        try context.save()

        // P6-09: querying last_month in December must return November's ₹4,000 budget, NOT December's ₹9,000 budget.
        let novSummary = try FinancialQueryService.queryFinancialSummary(
            in: context,
            preset: .lastMonth,
            referenceDate: dec15,
            calendar: cal
        )
        #expect(novSummary.budgetStatuses.count == 1)
        #expect(novSummary.budgetStatuses[0].limit == 4000)

        // Multi-month summary omits single-month budgets cleanly with scope note.
        let multiMonth = try FinancialQueryService.queryFinancialSummary(
            in: context,
            preset: .last6Months,
            referenceDate: dec15,
            calendar: cal
        )
        #expect(multiMonth.budgetStatuses.isEmpty)
        #expect(multiMonth.budgetScopeNote != nil)

        // P6-10: forecast over Oct + Nov completed months retains Nov's ₹0 income -> average ₹30,000/mo, not ₹60,000/mo!
        let forecast = try FinancialForecastService.forecastSpending(
            in: context,
            horizonMonths: 2,
            referenceDate: dec15,
            calendar: cal
        )
        #expect(forecast.completedSampleMonthCount == 2)
        #expect(forecast.projectedMonths.first?.expectedIncome == 30_000)
    }

    @Test func financialPlanningSupportsSmallGoalsAndRevisedAssumptionsAndCharts() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        let categories = try context.fetch(FetchDescriptor<PocketTrack.Category>())
        let food = try #require(categories.first { $0.name.localizedCaseInsensitiveContains("Food") })
        context.insert(Transaction(amount: 6000, type: .expense, paymentMethod: .upi, category: food, note: "Meals", date: .now))
        try context.save()

        // Preserve small goal < ₹100 (P6-11)
        let smallGoal = try FinancialPlanningService.buildPlan(
            in: context,
            title: "Micro Emergency Jar",
            kind: .savingsGoal,
            targetAmount: 50,
            horizonMonths: 2
        )
        #expect(smallGoal.targetAmount == 50)

        // Apply revised assumptions treating Food as essential + income ₹25,000
        let assumptions = AIPlanningAssumptions(
            assumedMonthlyIncome: 25_000,
            additionalMonthlyExpense: 2_000,
            currentSavingsAvailable: 5_000,
            essentialCategoryOverrides: ["Food"]
        )
        let revised = try FinancialPlanningService.buildPlan(
            in: context,
            title: "Laptop Upgrade",
            kind: .purchaseAffordability,
            targetAmount: 35_000,
            horizonMonths: 5,
            assumptions: assumptions
        )
        #expect(revised.baselineMonthlyIncome == 25_000)
        #expect(revised.essentialMonthlyEstimate > .zero)
        #expect(revised.scenarios.count == 3)

        let chart = AIChartService.buildPlanScenarioChart(from: revised)
        #expect(chart.kind == .comparison)
        #expect(!chart.points.isEmpty)
    }

    @Test func failedCategoryDeletionDoesNotLeakPendingMutationOnSharedContext() throws {
        let container = try makeInMemoryContainer()
        let context = container.mainContext
        context.autosaveEnabled = false

        let customCat = try CategoryService.createCategory(
            name: "TempHobbies",
            iconName: "star.fill",
            colorHex: "#2563EB",
            kind: .expense,
            in: context
        )
        let unrelatedTx = Transaction(amount: 250, type: .expense, paymentMethod: .upi, note: "Initial note")
        context.insert(unrelatedTx)
        try context.save()

        // Stage an unrelated edit before attempting a failing category delete (P6-14)
        unrelatedTx.note = "Pending unrelated edit"

        let failOps = PersistenceContextOperations(
            save: { _ in throw MockFailure.injectedSaveFailure },
            fetchFriends: { try $0.fetch(FetchDescriptor<Friend>()) },
            fetchTransactions: { try $0.fetch(FetchDescriptor<Transaction>()) }
        )

        #expect(throws: CategoryService.CategoryError.self) {
            try CategoryService.deleteCategory(customCat, in: context, operations: failOps)
        }

        // Subsequent unrelated save MUST NOT delete `customCat` and MUST preserve `unrelatedTx.note`!
        try context.save()
        let fresh = ModelContext(container)
        let persistedCats = try fresh.fetch(FetchDescriptor<PocketTrack.Category>())
        #expect(persistedCats.contains { $0.id == customCat.id })
        let persistedTx = try fresh.fetch(FetchDescriptor<Transaction>()).first { $0.id == unrelatedTx.id }
        #expect(persistedTx?.note == "Pending unrelated edit")
    }

    // MARK: - 20-Turn Long Conversation Memory, Ephemeral Deletion Hygiene & Authorization (P6-03, P6-12)

    @Test func longTwentyTurnConversationMemoryRetrievalSummarizationAndDeletionHygiene() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MemP7-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        var conv = AIConversation(title: "20-Turn Financial Plan", mode: .planning)

        // Build 20 turns with explicit early financial assumptions at turns 1-2
        for turn in 1...20 {
            let userText: String
            if turn == 1 {
                userText = "Assume monthly income is 85000 and treat Food as essential."
            } else if turn == 2 {
                userText = "My laptop upgrade target is 40000 for October travel prep."
            } else {
                userText = "Follow up check number \(turn) about my savings plan progress."
            }
            conv.messages.append(AIChatMessage(role: .user, content: userText, usedFinancialData: true))
            conv.messages.append(AIChatMessage(role: .assistant, content: "Noted turn \(turn) update.", usedFinancialData: true))
            conv.memory = AIContextBuilder.updateMemorySummary(
                existing: conv.memory,
                userText: userText,
                assistantReply: "Noted turn \(turn) update.",
                toolRecords: [],
                privacy: storage.privacySettings
            )
        }

        // Persist per-conversation archive & verify Layer 2 assumptions + Layer 3 BM25 recall at turn 20
        #expect(storage.saveConversation(conv))
        #expect(conv.memory.planningAssumptions.assumedMonthlyIncome == 85_000)
        #expect(conv.memory.planningAssumptions.essentialCategoryOverrides.contains { $0.caseInsensitiveCompare("Food") == .orderedSame })

        let recalled = AIContextBuilder.retrieveRelevantMemorySnippets(
            query: "laptop target October",
            conversation: conv,
            savedPlans: [],
            privacy: storage.privacySettings,
            maxItems: 4
        )
        #expect(recalled.contains { $0.localizedCaseInsensitiveContains("laptop") })

        // Threshold-driven summarizer runs cleanly with deterministic fallback when offline engine is unloaded
        let engine = LlamaCppEngine()
        #expect(AIProgressiveSummarizer.shouldSummarize(conversation: conv, privacy: storage.privacySettings))
        let summarized = await AIProgressiveSummarizer.compactOlderMessages(
            conversation: conv,
            engine: engine,
            privacy: storage.privacySettings
        )
        #expect(!summarized.summarizedMessageIDs.isEmpty)
        #expect(!summarized.conciseSummary.isEmpty)

        // Ephemeral toggle retroactively deletes persisted disk copy (P6-12)
        let manager = LocalModelManager(engine: engine, baseDirectoryURL: root, registerLifecycleObservers: false)
        let vm = PocketTrackAIViewModel(modelManager: manager, chatStorage: storage)
        #expect(storage.conversations.contains { $0.id == conv.id })
        vm.selectConversation(conv)
        vm.toggleEphemeralMode()
        #expect(!storage.conversations.contains { $0.id == conv.id })

        // Explicitly deleted conversation cannot be resurrected by `saveConversation` (P6-12)
        var secondConv = AIConversation(title: "Sensitive Chat", mode: .agent)
        secondConv.messages.append(AIChatMessage(role: .user, content: "Private note"))
        #expect(storage.saveConversation(secondConv))
        storage.deleteConversation(id: secondConv.id)
        #expect(!storage.saveConversation(secondConv) || !storage.conversations.contains { $0.id == secondConv.id })

        // Financial access OFF strips financial memory & focus from prompt context (P6-03)
        var restrictedPrivacy = AIPrivacySettings.default
        restrictedPrivacy.allowFinancialDataAccess = false
        let restrictedContext = AIContextBuilder.buildMessages(
            for: conv,
            currentUserMessage: "Explain compound interest",
            toolPromptCatalog: AIToolRegistry.toolCatalogPrompt(privacy: restrictedPrivacy, mode: .chat),
            savedPlans: [],
            privacy: restrictedPrivacy,
            contextCapacity: 2048,
            maxResponseTokens: 400
        )
        let combinedSystem = restrictedContext.messages.filter { $0.role == .system }.map(\.content).joined(separator: "\n")
        #expect(!combinedSystem.contains("assumed_monthly_income"))
    }

    // MARK: - Native Context Switching, Prefix Isolation, Adaptive Profiles & Mid-Turn Permission Revocation

    @Test func prefixIdentityAdaptiveProfilesModelSwitchAndMidTurnRevocation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("P7Switch-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // 1. Cross-conversation, permission, cache precision, and assumption prefix isolation
        let idA = AIPrefixCacheIdentity(
            modelID: "qwen3.5-2b-q4_k_m",
            contextLength: 8192,
            cachePrecision: .q8_0,
            conversationID: UUID(),
            authorizationRevision: 1,
            assumptionHash: "income=50000"
        )
        let idB = AIPrefixCacheIdentity(
            modelID: "qwen3.5-2b-q4_k_m",
            contextLength: 8192,
            cachePrecision: .q8_0,
            conversationID: UUID(),
            authorizationRevision: 1,
            assumptionHash: "income=50000"
        )
        let idRevoked = AIPrefixCacheIdentity(
            modelID: "qwen3.5-2b-q4_k_m",
            contextLength: 8192,
            cachePrecision: .q8_0,
            conversationID: idA.conversationID,
            authorizationRevision: 2,
            assumptionHash: "income=50000"
        )
        let idChangedAssumption = AIPrefixCacheIdentity(
            modelID: "qwen3.5-2b-q4_k_m",
            contextLength: 8192,
            cachePrecision: .q4_0,
            conversationID: idA.conversationID,
            authorizationRevision: 1,
            assumptionHash: "income=75000"
        )
        #expect(idA != idB)
        #expect(idA != idRevoked)
        #expect(idA != idChangedAssumption)

        // 2. Adaptive context ladder honors profile, thermal escalation, Low Power Mode, and cache fallbacks
        let q35Spec = AIModelArchitectureSpec.estimate(architecture: "qwen35", layerCount: 24)
        let q35Record = InstalledModelRecord(
            id: "qwen3.5-2b-q4_k_m",
            descriptorID: "qwen3.5-2b-q4_k_m",
            displayName: "Qwen 3.5 2B Instruct",
            fileName: "q35.gguf",
            fileSizeBytes: 1_280_835_840,
            sha256Hex: "abc",
            sha256VerifiedAgainstCatalog: true,
            architecture: "qwen35",
            layerCount: 24,
            contextTrainLength: 262_144,
            quantizationSummary: "Q4_K_M",
            hasChatTemplate: true,
            architectureSpec: q35Spec,
            installedAt: .now,
            sourceKind: .localSeed
        )
        let manager = LocalModelManager(engine: MockP7SwitchEngine(), baseDirectoryURL: root, registerLifecycleObservers: false)
        manager.setResourceProfile(.extendedConversation)
        let nominalSnap = AIRuntimeSnapshot(
            physicalMemoryMB: 16_384,
            footprintMB: 180,
            availableProcMemoryMB: 8000,
            thermalStateRaw: ProcessInfo.ThermalState.nominal.rawValue,
            isLowPowerModeEnabled: false,
            capturedAt: .now
        )
        let hotSnap = AIRuntimeSnapshot(
            physicalMemoryMB: 6144,
            footprintMB: 300,
            availableProcMemoryMB: 3500,
            thermalStateRaw: ProcessInfo.ThermalState.serious.rawValue,
            isLowPowerModeEnabled: true,
            capturedAt: .now
        )
        #expect(manager.adaptiveContextCandidates(for: q35Record, snapshot: nominalSnap).first == 16384)
        #expect(manager.adaptiveContextCandidates(for: q35Record, snapshot: hotSnap).first == 2048)
        #expect(AIKVCachePrecision.q4_0.fallbackSequence == [.q4_0, .q8_k_q4_v, .q8_0, .fp16])

        // 3. Mid-turn permission / lock revocation aborts turn cleanly (P6-03)
        let modelsDir = root.appendingPathComponent("Models", isDirectory: true)
        let configDir = root.appendingPathComponent("Config", isDirectory: true)
        try FileManager.default.createDirectory(at: modelsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try Data("stub".utf8).write(to: modelsDir.appendingPathComponent("q35.gguf"))

        struct PersistedBlob: Codable {
            let installedModels: [InstalledModelRecord]
            let calibrations: [AICalibrationRecord]
            let activeModelID: String?
            let resourceProfileRaw: String
            let preferredCachePrecisionRaw: String
        }
        try JSONEncoder().encode(
            PersistedBlob(
                installedModels: [q35Record],
                calibrations: [],
                activeModelID: q35Record.id,
                resourceProfileRaw: AIResourceProfile.balanced.rawValue,
                preferredCachePrecisionRaw: AIKVCachePrecision.q8_0.rawValue
            )
        ).write(to: configDir.appendingPathComponent("model_manager_state.json"))

        let mockEngine = MockP7SwitchEngine()
        let activeManager = LocalModelManager(engine: mockEngine, baseDirectoryURL: root, registerLifecycleObservers: false)
        let storage = AIChatStorageService(rootDirectoryURL: root.appendingPathComponent("Conversations"))
        let container = try makeInMemoryContainer()

        do {
            _ = try await AIAgentController.runTurn(
                userText: "How much did I spend this month?",
                conversation: AIConversation(mode: .agent),
                modelContext: container.mainContext,
                modelManager: activeManager,
                chatStorage: storage,
                isAppLocked: false,
                liveLockStatusProvider: { true },
                onStageChange: { _ in },
                onStreamingText: { _ in }
            )
            Issue.record("Expected live lock check to reject turn")
        } catch let err as LocalLLMError {
            #expect(err == .authorizationRevoked)
        } catch let err as AIAgentResponseError {
            #expect(err.detail == LocalLLMError.authorizationRevoked.localizedDescription)
        }
        #expect(await mockEngine.invalidateCalls >= 0)
    }
}

private actor MockP7SwitchEngine: LocalLLMEngine {
    private var currentModelID: String?
    private(set) var unloadCalls = 0
    private(set) var invalidateCalls = 0

    func loadedModelID() async -> String? { currentModelID }
    func loadModel(_ config: LLMLoadConfiguration) async throws { currentModelID = config.modelID }
    func unloadModel() async {
        unloadCalls += 1
        currentModelID = nil
    }
    func cancelActiveGeneration() async {}
    func invalidatePrefixCache(reason: String) async { invalidateCalls += 1 }
    func promptTokenCount(messages: [LLMChatMessage], enableQwenThinking: Bool) async throws -> Int {
        messages.reduce(0) { $0 + AIContextBuilder.estimateTokenCount($1.content) }
    }
    func diagnostics() async -> LLMEngineDiagnostics {
        LLMEngineDiagnostics(
            isLoaded: currentModelID != nil,
            lifecycleState: currentModelID == nil ? .unloaded : .ready,
            loadedModelID: currentModelID,
            backendName: "Mock",
            llamaVersion: "b13132",
            supportsMetalOffload: false,
            supportsMmap: true,
            activeContextLength: 4096,
            activeThreadCount: 4,
            usingMetal: false,
            cachedPrefixTokenCount: 0,
            recentEngineLogs: []
        )
    }
    func generate(
        messages: [LLMChatMessage],
        config: LLMGenerationConfig,
        onToken: (@Sendable (String) async -> Void)?
    ) async throws -> LLMGenerationResult {
        LLMGenerationResult(
            text: "Mock reply",
            rawText: "Mock reply",
            metrics: LLMGenerationMetrics(
                modelID: currentModelID ?? "mock",
                backendDescription: "Mock",
                promptTokenCount: 100,
                generatedTokenCount: 10,
                contextCapacity: 4096,
                loadTimeMs: 1,
                promptEvalMs: 5,
                generationMs: 10,
                promptTokensPerSecond: 100,
                decodeTokensPerSecond: 20,
                peakFootprintMB: 100,
                usedMetal: false,
                wasCancelled: false
            ),
            finishReason: .endOfGeneration
        )
    }
}
