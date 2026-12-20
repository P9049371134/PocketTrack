// SPDX-License-Identifier: MIT
import Foundation
import XCTest
import SpokenINR

final class SpokenINRTests: XCTestCase {
    private func readings(_ input: String) -> [SpokenINR.Reading] {
        SpokenINR.parse(input).map(\.reading)
    }

    func testEnglishAndIndianScales() {
        XCTAssertEqual(readings("I paid one hundred rupees"), [.amount(100)])
        XCTAssertEqual(readings("two lakh rupees"), [.amount(200_000)])
        XCTAssertEqual(readings("one crore rupees"), [.amount(10_000_000)])
        XCTAssertEqual(readings("₹1,25,000.50"), [.amount(Decimal(12_500_050) / 100)])
    }

    func testHindi() {
        XCTAssertEqual(readings("Maine petrol ke liye do sau rupaye diye"), [.amount(200)])
        XCTAssertEqual(readings("दो सौ रुपये"), [.amount(200)])
    }

    func testMarathiAndDevanagariDigits() {
        XCTAssertEqual(readings("Mi shambhar rupaye tea var kharch kele"), [.amount(100)])
        XCTAssertEqual(readings("दोनशे रुपये"), [.amount(200)])
        XCTAssertEqual(readings("₹१२५.५०"), [.amount(Decimal(12550) / 100)])
    }

    func testPaise() {
        XCTAssertEqual(readings("fifty paise"), [.amount(Decimal(50) / 100)])
        XCTAssertEqual(readings("ten rupees and five paise"), [.amount(Decimal(1005) / 100)])
    }

    func testPaiseOverOneRupeeAndMixedLanguageConjunctions() {
        XCTAssertEqual(readings("150 paise"), [.amount(Decimal(150) / 100)])
        XCTAssertEqual(readings("दोन रुपये आणि पन्नास पैसे"), [.amount(Decimal(250) / 100)])
        XCTAssertEqual(readings("दो रुपये और पचास पैसे"), [.amount(Decimal(250) / 100)])
    }

    func testSpokenAndUnicodeMinusBeforeCurrency() {
        for text in ["minus ₹20", "negative INR 100", "−₹50"] {
            XCTAssertEqual(readings(text), [.invalidAmount], text)
        }
    }

    func testAmbiguityIsExplicit() {
        XCTAssertEqual(readings("two fifty"), [.ambiguous([250, Decimal(250) / 100])])
    }

    func testValidationDoesNotRoundOrFlipSigns() {
        for text in ["₹0", "₹-20", "-₹10", "minus five rupees", "₹2.345", "₹2.12345678", "₹1000000000"] {
            XCTAssertEqual(readings(text), [.invalidAmount], text)
        }
    }

    func testUnsupportedCurrencies() {
        XCTAssertEqual(readings("$25"), [.unsupportedCurrency])
        XCTAssertEqual(readings("25 EUR"), [.unsupportedCurrency])
    }

    func testSkipNonMonetaryNumbers() {
        for text in ["", "no amount", "ref 312", "10:30", "2 cups", "9876543210", "TXN884"] {
            XCTAssertEqual(readings(text), [], text)
        }
    }

    func testMultipleMatchesAndUTF16Offsets() throws {
        let input = "☕️ 🧾 ₹25; पेट्रोल दोनशे रुपये"
        let found = SpokenINR.parse(input)
        XCTAssertEqual(found.map(\.reading), [.amount(25), .amount(200)])
        XCTAssertEqual(found.map(\.text), ["₹25", "दोनशे रुपये"])
        for match in found {
            let range = try XCTUnwrap(Range(match.range, in: input))
            XCTAssertEqual(String(input[range]), match.text)
        }
    }

    func testExcludedRange() {
        let input = "🧾 123; ₹40"
        let ignored = (input as NSString).range(of: "123")
        XCTAssertEqual(SpokenINR.parse(input, excluding: [ignored]).map(\.reading), [.amount(40)])
    }
}
