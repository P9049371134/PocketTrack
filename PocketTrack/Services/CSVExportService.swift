//
//  CSVExportService.swift
//  PocketTrack
//

import Foundation
import SwiftData

/// Generates Excel-compatible UTF-8 BOM CSV exports for Personal Transactions and Friends Ledger.
@MainActor
enum CSVExportService {
    private static let utf8BOM = "\u{FEFF}"

    private static let excelDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    /// Exports only personal expenses and income (`isPersonalCashflow == true`), excluding friend transactions.
    static func exportPersonalTransactionsCSV(from context: ModelContext) throws -> String {
        let allTransactions = try context.fetch(
            FetchDescriptor<Transaction>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        )
        let personal = allTransactions.filter { $0.isPersonalCashflow }
        return buildPersonalTransactionsCSV(from: personal)
    }

    static func buildPersonalTransactionsCSV(from transactions: [Transaction]) -> String {
        var lines: [String] = [
            "Transaction ID,Date,Type,Category,Amount,Payment Method,Note"
        ]

        let sortedPersonal = transactions
            .filter { $0.isPersonalCashflow }
            .sorted { $0.date > $1.date }

        for tx in sortedPersonal {
            let row = [
                csvField(tx.id.uuidString, isNumeric: true),
                csvField(excelDateFormatter.string(from: tx.date), isNumeric: true),
                csvField(tx.type.displayName),
                csvField(tx.category?.name ?? "Uncategorized"),
                csvField(BackupService.canonicalDecimalString(tx.amount), isNumeric: true),
                csvField(tx.paymentMethod.displayName),
                csvField(tx.note)
            ].joined(separator: ",")
            lines.append(row)
        }

        return utf8BOM + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Exports Friends Ledger entries separately from personal cashflow.
    static func exportFriendsLedgerCSV(from context: ModelContext) throws -> String {
        let entries = try context.fetch(
            FetchDescriptor<FriendLedgerEntry>(sortBy: [SortDescriptor(\.date, order: .reverse)])
        )
        return buildFriendsLedgerCSV(from: entries)
    }

    static func buildFriendsLedgerCSV(from entries: [FriendLedgerEntry]) -> String {
        var lines: [String] = [
            "Entry ID,Date,Friend Name,Operation,Signed Amount,Amount,Payment Method,Linked Transaction ID,Note"
        ]

        let sorted = entries.sorted { $0.date > $1.date }

        for entry in sorted {
            let row = [
                csvField(entry.id.uuidString, isNumeric: true),
                csvField(excelDateFormatter.string(from: entry.date), isNumeric: true),
                csvField(entry.friend?.name ?? "Unknown"),
                csvField(entry.kind.displayName),
                csvField(BackupService.canonicalDecimalString(entry.signedAmount), isNumeric: true),
                csvField(BackupService.canonicalDecimalString(entry.amount), isNumeric: true),
                csvField(entry.paymentMethod.displayName),
                csvField(entry.linkedTransaction?.id.uuidString ?? "", isNumeric: true),
                csvField(entry.note)
            ].joined(separator: ",")
            lines.append(row)
        }

        return utf8BOM + lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Formats a CSV cell per RFC 4180 and neutralizes spreadsheet formula injection on text cells.
    private static func csvField(_ raw: String, isNumeric: Bool = false) -> String {
        var value = raw
        if !isNumeric {
            let trimmedLeading = value.drop(while: { $0 == " " || $0 == "\t" })
            let startsUnsafe = value.first.map { ["=", "+", "-", "@", "\t", "\r", "\n"].contains($0) } == true
            let trimmedStartsFormula = trimmedLeading.first.map { ["=", "+", "-", "@"].contains($0) } == true
            if startsUnsafe || trimmedStartsFormula {
                value = "'" + value
            }
        }

        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }
}
