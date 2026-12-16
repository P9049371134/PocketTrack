//
//  NaturalLanguageDraftParserTests.swift
//  PocketTrackTests
//
//  Deterministic unit tests for offline Smart Add NLP extraction across English,
//  Romanized Hindi, Romanized Marathi, INR abbreviations, relative/explicit dates,
//  payment methods, quantity/time disambiguation, and friend-ledger intent rules.
//

import Foundation
import Testing
@testable import PocketTrack

struct NaturalLanguageDraftParserTests {
    private let istCalendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Kolkata") ?? .current
        return cal
    }()

    /// Fixed reference date: Wednesday, 09 Dec 2026 at 14:00 IST.
    private var fixedReferenceDate: Date {
        var comps = DateComponents()
        comps.calendar = istCalendar
        comps.timeZone = istCalendar.timeZone
        comps.year = 2026
        comps.month = 12
        comps.day = 9
        comps.hour = 14
        comps.minute = 0
        return istCalendar.date(from: comps)!
    }

    private var sampleFriends: [SmartFriendCandidateInput] {
        [
            SmartFriendCandidateInput(id: UUID(), name: "Rahul", balance: Decimal(500)),
            SmartFriendCandidateInput(id: UUID(), name: "Amit", balance: Decimal(-1000))
        ]
    }

    private var sampleCategories: [CategorySuggestionSnapshot] {
        [
            CategorySuggestionSnapshot(id: UUID(), name: "Food & Dining", iconName: "fork.knife", colorHex: "#F97316", kind: .expense, sortOrder: 0, isArchived: false),
            CategorySuggestionSnapshot(id: UUID(), name: "Groceries", iconName: "cart.fill", colorHex: "#16A34A", kind: .expense, sortOrder: 1, isArchived: false),
            CategorySuggestionSnapshot(id: UUID(), name: "Fuel", iconName: "fuelpump.fill", colorHex: "#2563EB", kind: .expense, sortOrder: 2, isArchived: false),
            CategorySuggestionSnapshot(id: UUID(), name: "Subscriptions", iconName: "play.tv.fill", colorHex: "#7C3AED", kind: .expense, sortOrder: 3, isArchived: false),
            CategorySuggestionSnapshot(id: UUID(), name: "Salary", iconName: "indianrupeesign.circle.fill", colorHex: "#0C8655", kind: .income, sortOrder: 4, isArchived: false),
            CategorySuggestionSnapshot(id: UUID(), name: "Freelance", iconName: "laptopcomputer", colorHex: "#0D9488", kind: .income, sortOrder: 5, isArchived: false)
        ]
    }

    // MARK: - Basic Personal Expense & Income + INR Formats (Tests 1-7, 23)

    @Test func englishBasicExpenseINRDecimalAndUPIRecognition() {
        let result = NaturalLanguageDraftParser.parse(
            "Spent 250 on lunch using UPI",
            categories: sampleCategories,
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(result.operation.value == .expense)
        #expect(result.amount.value == Decimal(250))
        #expect(result.payment.method == .upi)
        #expect(result.payment.status == .detected)
        #expect(result.purposeNote.value == "Lunch")
        #expect(result.categorySuggestions.primary?.categoryName == "Food & Dining")
    }

    @Test func englishIncomeSalaryAndFreelanceRecognition() {
        let salary = NaturalLanguageDraftParser.parse(
            "Received 15000 salary today",
            categories: sampleCategories,
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(salary.operation.value == .income)
        #expect(salary.amount.value == Decimal(15000))
        #expect(salary.categorySuggestions.primary?.categoryName == "Salary")
        #expect(salary.date.status == .detected)

        let freelance = NaturalLanguageDraftParser.parse(
            "Received 5000 from freelance website work",
            categories: sampleCategories,
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(freelance.operation.value == .income)
        #expect(freelance.amount.value == Decimal(5000))
        #expect(freelance.categorySuggestions.primary?.categoryName == "Freelance")
    }

    @Test func inrFormatsCommasDecimalsKAndLakhNotation() {
        let commaResult = NaturalLanguageDraftParser.parse("Bought groceries for ₹1,250.50", categories: sampleCategories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(commaResult.amount.value == Decimal(string: "1250.50"))
        #expect(commaResult.categorySuggestions.primary?.categoryName == "Groceries")

        let indianGrouping = NaturalLanguageDraftParser.parse("Paid INR 1,25,000 for rent", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(indianGrouping.amount.value == Decimal(125_000))

        let kAbbreviation = NaturalLanguageDraftParser.parse("Spent 1.5k on shopping", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(kAbbreviation.amount.value == Decimal(1500))

        let lakhResult = NaturalLanguageDraftParser.parse("Received 1 lakh salary", categories: sampleCategories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(lakhResult.operation.value == .income)
        #expect(lakhResult.amount.value == Decimal(100_000))

        let decimalLakh = NaturalLanguageDraftParser.parse("Received 1.5 lakh bonus", categories: sampleCategories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(decimalLakh.amount.value == Decimal(150_000))
    }

    // MARK: - Invalid Amounts, Foreign Currencies, Multiple Transactions, Quantity & Time (Tests 8-13)

    @Test func rejectsZeroNegativeInvalidAndUnsupportedForeignCurrencies() {
        let zero = NaturalLanguageDraftParser.parse("Spent 0 on lunch", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(zero.amount.value == nil)

        let negative = NaturalLanguageDraftParser.parse("Spent -250 on lunch", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(negative.amount.value == nil)
        #expect(!negative.warnings.isEmpty)

        let usd = NaturalLanguageDraftParser.parse("Spent $25 on lunch", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(usd.amount.value == nil)
        #expect(usd.amount.status == .unsupported)

        let eur = NaturalLanguageDraftParser.parse("Paid 50 EUR for hotel", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(eur.amount.value == nil)
        #expect(eur.amount.status == .unsupported)
    }

    @Test func multipleTransactionsWarnWithoutCombiningAndAmbiguousAmountsSurfaceCandidates() {
        let multi = NaturalLanguageDraftParser.parse(
            "Spent 200 on food and 100 on travel",
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(multi.hasMultipleTransactionsSignal == true)
        #expect(multi.amount.value == nil)
        #expect(multi.amount.status == .ambiguous)
        #expect(multi.amountCandidates.count == 2)
        #expect(!multi.warnings.isEmpty)
    }

    @Test func ignoresQuantityAndTimeWhenExtractingMonetaryAmount() {
        let result = NaturalLanguageDraftParser.parse(
            "Bought 2 coffees for 150 at 5 PM",
            categories: sampleCategories,
            referenceDate: fixedReferenceDate,
            calendar: istCalendar
        )
        #expect(result.amount.value == Decimal(150))
        #expect(result.hasExplicitTime == true)
        let hour = istCalendar.component(.hour, from: result.date.value!)
        #expect(hour == 17)
    }

    // MARK: - Payment Methods (Tests 14-17)

    @Test func paymentMethodUPIvsCashvsMissingvsUnsupported() {
        let gpay = NaturalLanguageDraftParser.parse("Paid 120 coffee on GPay", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(gpay.payment.method == .upi)

        let cash = NaturalLanguageDraftParser.parse("Paid 500 for petrol in cash yesterday", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(cash.payment.method == .cash)

        let missing = NaturalLanguageDraftParser.parse("Bought groceries for 450", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(missing.payment.method == nil)
        #expect(missing.payment.status == .missing)

        let card = NaturalLanguageDraftParser.parse("Paid 999 by credit card", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(card.payment.method == nil)
        #expect(card.payment.status == .unsupported)
        #expect(card.payment.unsupportedMethodName == "Credit Card")
    }

    // MARK: - Dates (Tests 18-22)

    @Test func datesRelativeExplicitInvalidFutureAndAmbiguousHindi() throws {
        // Yesterday
        let yesterdayRes = NaturalLanguageDraftParser.parse("Paid 500 for petrol in cash yesterday", referenceDate: fixedReferenceDate, calendar: istCalendar)
        let yDate = try #require(yesterdayRes.date.value)
        #expect(istCalendar.component(.day, from: yDate) == 8)

        // Two days ago
        let twoDaysAgo = NaturalLanguageDraftParser.parse("Spent 300 two days ago", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(istCalendar.component(.day, from: try #require(twoDaysAgo.date.value)) == 7)

        // Last Monday from Wednesday 09 Dec 2026 -> 07 Dec 2026
        let lastMon = NaturalLanguageDraftParser.parse("Spent 400 last Monday", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(istCalendar.component(.day, from: try #require(lastMon.date.value)) == 7)

        // Explicit written month date with inferred year
        let explicitWritten = NaturalLanguageDraftParser.parse("Paid 500 on 5 December", referenceDate: fixedReferenceDate, calendar: istCalendar)
        let d5 = try #require(explicitWritten.date.value)
        #expect(istCalendar.component(.day, from: d5) == 5)
        #expect(istCalendar.component(.month, from: d5) == 12)
        #expect(istCalendar.component(.year, from: d5) == 2026)

        // Invalid date (31 Feb)
        let invalidDate = NaturalLanguageDraftParser.parse("Spent 200 on 31/02/2026", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(invalidDate.date.value == nil)
        #expect(invalidDate.date.status == .missing)

        // Future date warning
        let future = NaturalLanguageDraftParser.parse("Pay 500 tomorrow", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(future.isFutureDate == true)
        #expect(!future.warnings.isEmpty)

        // Ambiguous Hindi "kal" without clear tense -> flags ambiguous + offers Yesterday/Tomorrow candidates
        let ambiguousKal = NaturalLanguageDraftParser.parse("Kal 500 petrol", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(ambiguousKal.date.status == .ambiguous)
        #expect(ambiguousKal.dateCandidates.count == 2)

        // Marathi "udya" -> future
        let udya = NaturalLanguageDraftParser.parse("Udya 500 petrol bharayche", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(udya.isFutureDate == true)
    }

    // MARK: - Romanized Hindi & Marathi (Tests 24-25)

    @Test func romanizedHindiAndMarathiPatterns() throws {
        // Hindi expense today
        let hiExpense = NaturalLanguageDraftParser.parse("Aaj khane pe 250 kharch kiye", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(hiExpense.operation.value == .expense)
        #expect(hiExpense.amount.value == Decimal(250))
        #expect(istCalendar.component(.day, from: try #require(hiExpense.date.value)) == 9)

        // Hindi expense kal + past cue
        let hiKal = NaturalLanguageDraftParser.parse("Kal petrol ke liye 500 diye", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(hiKal.operation.value == .expense)
        #expect(hiKal.amount.value == Decimal(500))
        #expect(istCalendar.component(.day, from: try #require(hiKal.date.value)) == 8)

        // Hindi salary
        let hiIncome = NaturalLanguageDraftParser.parse("Salary 15000 mili", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(hiIncome.operation.value == .income)
        #expect(hiIncome.amount.value == Decimal(15000))

        // Hindi friend loan
        let hiLoan = NaturalLanguageDraftParser.parse("Rahul ko 500 udhar diye", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(hiLoan.operation.value == .friendReceivable)
        #expect(hiLoan.amount.value == Decimal(500))
        #expect(hiLoan.friendResolution.matchedFriend?.name == "Rahul")

        // Marathi expense today
        let mrExpense = NaturalLanguageDraftParser.parse("Aaj jevanavar 250 kharch kele", categories: sampleCategories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(mrExpense.operation.value == .expense)
        #expect(mrExpense.amount.value == Decimal(250))
        #expect(mrExpense.categorySuggestions.primary?.categoryName == "Food & Dining")

        // Marathi petrol
        let mrPetrol = NaturalLanguageDraftParser.parse("Petrol sathi 500 dile", categories: sampleCategories, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(mrPetrol.operation.value == .expense)
        #expect(mrPetrol.amount.value == Decimal(500))
        #expect(mrPetrol.categorySuggestions.primary?.categoryName == "Fuel")

        // Marathi friend repayment
        let mrRepay = NaturalLanguageDraftParser.parse("Rahul kadun 300 parat milale", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(mrRepay.operation.value == .friendRepaymentFromFriend)
        #expect(mrRepay.amount.value == Decimal(300))
        #expect(mrRepay.friendResolution.matchedFriend?.name == "Rahul")

        // Marathi cash expense
        let mrCash = NaturalLanguageDraftParser.parse("Kal 100 rupaye cash dile", referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(mrCash.operation.value == .expense)
        #expect(mrCash.amount.value == Decimal(100))
        #expect(mrCash.payment.method == .cash)
    }

    // MARK: - Friend Ledger Operations & Disambiguation (Tests 30-37)

    @Test func friendOperationsMissingAmbiguousAndAmbiguousPayment() {
        // Lending
        let lent = NaturalLanguageDraftParser.parse("Gave Rahul 500 as a loan", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(lent.operation.value == .friendReceivable)
        #expect(lent.friendResolution.matchedFriend?.name == "Rahul")
        #expect(lent.amount.value == Decimal(500))

        // Borrowing
        let borrowed = NaturalLanguageDraftParser.parse("Borrowed 1000 from Amit", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(borrowed.operation.value == .friendPayable)
        #expect(borrowed.friendResolution.matchedFriend?.name == "Amit")
        #expect(borrowed.amount.value == Decimal(1000))

        // Repayment received
        let repayIn = NaturalLanguageDraftParser.parse("Received 300 back from Rahul", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(repayIn.operation.value == .friendRepaymentFromFriend)
        #expect(repayIn.amount.value == Decimal(300))

        // Repayment made
        let repayOut = NaturalLanguageDraftParser.parse("Returned 400 to Amit", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(repayOut.operation.value == .friendRepaymentToFriend)
        #expect(repayOut.friendResolution.matchedFriend?.name == "Amit")
        #expect(repayOut.amount.value == Decimal(400))

        // Ambiguous friend payment ("Paid Rahul 500")
        let ambiguousPay = NaturalLanguageDraftParser.parse("Paid Rahul 500", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(ambiguousPay.operation.value == nil)
        #expect(ambiguousPay.operation.status == .ambiguous)
        #expect(ambiguousPay.ambiguousOperationOptions.contains(.friendReceivable))
        #expect(ambiguousPay.ambiguousOperationOptions.contains(.friendRepaymentToFriend))

        // Ambiguous duplicate friend first names
        let multiRahul = [
            SmartFriendCandidateInput(id: UUID(), name: "Rahul Sharma", balance: .zero),
            SmartFriendCandidateInput(id: UUID(), name: "Rahul Verma", balance: .zero)
        ]
        let ambigFriend = NaturalLanguageDraftParser.parse("Gave Rahul 500 as a loan", friends: multiRahul, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(ambigFriend.friendResolution.status == .ambiguous)
        #expect(ambigFriend.friendResolution.candidates.count == 2)
        #expect(ambigFriend.friendResolution.matchedFriend == nil)

        // Missing friend (must NOT convert loan into personal expense)
        let missingFriend = NaturalLanguageDraftParser.parse("Gave Vikram 500 as a loan", friends: sampleFriends, referenceDate: fixedReferenceDate, calendar: istCalendar)
        #expect(missingFriend.operation.value == .friendReceivable)
        #expect(missingFriend.friendResolution.status == .missing)
        #expect(missingFriend.friendResolution.matchedFriend == nil)
        #expect(missingFriend.friendResolution.rawExtractedName == "Vikram")
    }
}
