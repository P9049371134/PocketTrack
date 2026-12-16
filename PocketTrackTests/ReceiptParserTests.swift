//
//  ReceiptParserTests.swift
//  PocketTrackTests
//
//  Pure deterministic unit tests for `ReceiptParser` covering Indian amounts,
//  GST/discounts, cash tendered/change, UPI confirmations, failed/pending/refund
//  screens, merchant extraction, date/time parsing, and payment method indicators.
//

import Foundation
import Testing
@testable import PocketTrack

@MainActor
struct ReceiptParserTests {
    private var istCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }

    // MARK: - Section 24 Sample Fixtures

    @Test func restaurantReceiptFixture() {
        let receipt = """
        Test Cafe
        Date: 09/12/2026
        Food: 350.00
        CGST: 8.75
        SGST: 8.75
        Grand Total: ₹367.50
        Payment: UPI
        """

        let result = ReceiptParser.parse(text: receipt, calendar: istCalendar)
        #expect(result.amount.value == Decimal(string: "367.50"))
        #expect(result.amount.reliability == .high)
        #expect(result.merchant.value == "Test Cafe")
        if case .supported(let method, _) = result.paymentIndicator {
            #expect(method == .upi)
        } else {
            Issue.record("Expected UPI payment indicator")
        }

        let comps = istCalendar.dateComponents([.year, .month, .day], from: result.date.value ?? .distantPast)
        #expect(comps.year == 2026)
        #expect(comps.month == 12)
        #expect(comps.day == 9)
    }

    @Test func groceryReceiptFixtureHandlesSubtotalDiscountTenderedAndChange() {
        let receipt = """
        Test Grocery
        Date: 08-12-2026
        Subtotal: 1250.00
        Discount: 100.00
        Grand Total: 1150.00
        Cash Received: 1500.00
        Change: 350.00
        """

        let result = ReceiptParser.parse(text: receipt, calendar: istCalendar)
        #expect(result.amount.value == Decimal(1150))
        #expect(result.merchant.value == "Test Grocery")
        if case .supported(let method, _) = result.paymentIndicator {
            #expect(method == .cash)
        } else {
            Issue.record("Expected Cash payment indicator")
        }

        let comps = istCalendar.dateComponents([.year, .month, .day], from: result.date.value ?? .distantPast)
        #expect(comps.day == 8)
        #expect(comps.month == 12)
        #expect(comps.year == 2026)
    }

    @Test func upiPaymentConfirmationFixture() {
        let screenshot = """
        Google Pay
        Payment Successful
        Paid to Test Fuel Station
        ₹1,250.00
        09 December 2026, 06:45 PM
        UPI Transaction ID: 432198765432
        """

        let result = ReceiptParser.parse(text: screenshot, calendar: istCalendar)
        #expect(result.amount.value == Decimal(1250))
        #expect(result.merchant.value == "Test Fuel Station")
        #expect(result.upiAppBrand == "Google Pay")
        #expect(result.isUPIScreenshot == true)
        #expect(result.paymentStatus == .upiSuccess)
        if case .supported(let method, _) = result.paymentIndicator {
            #expect(method == .upi)
        } else {
            Issue.record("Expected UPI method")
        }

        let comps = istCalendar.dateComponents([.year, .month, .day, .hour, .minute], from: result.date.value ?? .distantPast)
        #expect(comps.day == 9)
        #expect(comps.month == 12)
        #expect(comps.year == 2026)
        #expect(comps.hour == 18)
        #expect(comps.minute == 45)
    }

    @Test func failedAndPendingUPIPaymentsProduceWarningsAndBlockStandardExpense() {
        let failed = """
        PhonePe
        Payment Failed
        Amount: ₹450.00
        """
        let failedResult = ReceiptParser.parse(text: failed, calendar: istCalendar)
        #expect(failedResult.paymentStatus == .failed)
        #expect(failedResult.paymentStatus.blocksStandardExpense == true)
        #expect(!failedResult.warnings.isEmpty)

        let pending = """
        Paytm
        Payment Pending
        Paid to Test Store
        Rs. 320.00
        """
        let pendingResult = ReceiptParser.parse(text: pending, calendar: istCalendar)
        #expect(pendingResult.paymentStatus == .pending)
        #expect(pendingResult.paymentStatus.blocksStandardExpense == true)
        #expect(!pendingResult.warnings.isEmpty)
    }

    @Test func refundAndIncomingMoneyReceivedAreFlagged() {
        let refund = """
        Amazon Pay
        Refund Initiated
        Amount: ₹799.00
        """
        let refundResult = ReceiptParser.parse(text: refund, calendar: istCalendar)
        #expect(refundResult.paymentStatus == .refund)
        #expect(refundResult.paymentStatus.blocksStandardExpense == true)

        let received = """
        Google Pay
        Money Received from Test Sender
        ₹2,000.00
        """
        let receivedResult = ReceiptParser.parse(text: received, calendar: istCalendar)
        #expect(receivedResult.paymentStatus == .incomingReceived)
        #expect(receivedResult.paymentStatus.blocksStandardExpense == true)
    }

    @Test func ambiguousReceiptFixtureSurfacesCandidatesInsteadOfGuessing() {
        let ambiguous = """
        Subtotal: 200.00
        Amount: 250.00
        Payment: 300.00
        """

        let result = ReceiptParser.parse(text: ambiguous, calendar: istCalendar)
        #expect(result.amount.value == nil)
        #expect(result.amount.reliability == .ambiguous)
        #expect(result.amountCandidates.map(\.amount).contains(Decimal(250)))
        #expect(result.amountCandidates.map(\.amount).contains(Decimal(300)))
    }

    // MARK: - Indian Currency, Metadata Rejection & Missing Amounts

    @Test func indianCommaAndCurrencyFormatsAndInvoiceRejection() {
        let receipt = """
        TAX INVOICE
        Test Electronics Mart
        GSTIN: 27ABCDE1234F1Z5
        Invoice No: 987654321
        Phone: 9876543210
        Available Balance: ₹2,50,000.00
        Net Payable: ₹1,25,000.50
        """

        let result = ReceiptParser.parse(text: receipt, calendar: istCalendar)
        #expect(result.amount.value == Decimal(string: "125000.50"))
        #expect(result.invoiceNumber == "987654321")
        #expect(result.merchant.value == "Test Electronics Mart")
    }

    @Test func missingAmountAndMissingMerchantReturnMissingState() {
        let minimal = """
        TAX INVOICE
        Thank you
        """
        let result = ReceiptParser.parse(text: minimal, calendar: istCalendar)
        #expect(result.amount.value == nil)
        #expect(result.amount.reliability == .missing)
        #expect(result.merchant.value == nil)
        #expect(result.merchant.reliability == .missing)
        #expect(result.date.value == nil)
        #expect(result.date.reliability == .missing)
    }

    @Test func rejectsZeroNegativeAndOutOfRangeAmounts() {
        let badAmounts = """
        Total Amount: ₹0.00
        Previous Balance: 999999999999.00
        """
        let result = ReceiptParser.parse(text: badAmounts, calendar: istCalendar)
        #expect(result.amount.value == nil)
        #expect(result.amountCandidates.isEmpty)
    }

    // MARK: - Dates & Payment Methods

    @Test func dateFormatsInvalidDatesAndAmbiguousDateWarning() {
        // Valid ISO and textual dates, ignoring Expiry Date
        let receipt = """
        Test Pharmacy
        Exp Date: 31/12/2029
        Bill Date: 2026-11-24
        Total: Rs 410
        """
        let result = ReceiptParser.parse(text: receipt, calendar: istCalendar)
        let comps = istCalendar.dateComponents([.year, .month, .day], from: result.date.value ?? .distantPast)
        #expect(comps.year == 2026)
        #expect(comps.month == 11)
        #expect(comps.day == 24)

        // Invalid date (Feb 31) rejected cleanly
        let invalid = """
        Date: 31/02/2026
        Total: ₹100.00
        """
        let invalidResult = ReceiptParser.parse(text: invalid, calendar: istCalendar)
        #expect(invalidResult.date.value == nil)

        // Ambiguous date (05/06/2026) warns and parses as DD/MM
        let ambiguousDate = """
        Date: 05/06/2026
        Total: ₹100.00
        """
        let ambigResult = ReceiptParser.parse(text: ambiguousDate, calendar: istCalendar)
        let ambigComps = istCalendar.dateComponents([.day, .month], from: ambigResult.date.value ?? .distantPast)
        #expect(ambigComps.day == 5)
        #expect(ambigComps.month == 6)
        #expect(ambigResult.warnings.contains { $0.contains("DD/MM") })
    }

    @Test func unsupportedCardPaymentIsFlaggedNotCoerced() {
        let cardReceipt = """
        Test Bistro
        Grand Total: ₹890.00
        Paid via Credit Card
        """
        let result = ReceiptParser.parse(text: cardReceipt, calendar: istCalendar)
        if case .unsupported(let label, _) = result.paymentIndicator {
            #expect(label == "Credit Card")
        } else {
            Issue.record("Expected unsupported Credit Card indicator")
        }
        #expect(result.warnings.contains { $0.contains("Credit Card") })
    }
}
