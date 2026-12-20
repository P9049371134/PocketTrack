# SpokenINR

SpokenINR extracts possible rupee amounts from short text or speech transcripts in Swift. It uses Foundation and runs locally. You can use it without an iOS app, speech recognition service, network connection or model download.

```swift
import SpokenINR

let matches = SpokenINR.parse("🧾 दो सौ रुपये; fifty paise")
for match in matches {
    switch match.reading {
    case .amount(let rupees):
        print(match.text, rupees)
    case .ambiguous(let options):
        print("Ask which amount was intended", options)
    case .unsupportedCurrency, .invalidAmount:
        print("Check this entry", match.text)
    }
}
```

## Examples

| Transcript | Expected reading |
| --- | --- |
| `two lakh rupees` | ₹2,00,000 |
| `do sau rupaye` | ₹200 |
| `दोनशे रुपये` | ₹200 |
| `₹१२५.५०` | ₹125.50 |
| `ten rupees and five paise` | ₹10.05 |
| `two fifty` | Ambiguous between ₹250 and ₹2.50 |
| `25 EUR` | Unsupported currency |
| `2 cups` or `ref 312` | No match |

## Run the tests

With Swift 5.9 or later installed, run these commands from a terminal. Sparse checkout selects the package files without checking out the iOS app.

```sh
git clone --depth 1 --filter=blob:none --sparse https://github.com/P9049371134/PocketTrack.git
cd PocketTrack
git sparse-checkout set Packages/SpokenINR
swift test --package-path Packages/SpokenINR
```

If you already have the package folder, run `swift test` inside it.

## Add to a Swift project

Copy this entire folder, including `LICENSE`, into `Vendor/SpokenINR` in your project. In Xcode, use **Add Package Dependencies → Add Local** and select the copied folder. For a SwiftPM project, add `.package(path: "Vendor/SpokenINR")` to the manifest's dependencies and `.product(name: "SpokenINR", package: "SpokenINR")` to your target dependencies.

## Handling real input

- Each match contains the exact matched text, its UTF-16 `NSRange` in the original string, and a reading. To skip a known identifier or date, use `SpokenINR.parse(input, excluding: [range])` with ranges from that same string.
- INR amounts use `Decimal`. The accepted range is ₹0.01 to ₹99,99,99,999.99. The parser flags excess precision in numeric literals.
- Language coverage is phrase-based. Unusual spellings, unsupported currencies, malformed numbers, dates and other identifiers can be misread. Ask for confirmation before recording a transaction. Avoid logging sensitive transcripts.

## Contributing

Please include a short synthetic example, the expected result and a regression test in `Tests/SpokenINRTests`. Include the output of `swift --version` and `swift test`. Never post personal transactions or voice recordings.

## License

The files in this standalone package are available under the [MIT License](LICENSE). The package is derived from PocketTrack's amount parsing logic. The license covers only this directory. PocketTrack app code, designs, name, icons and other branding remain reserved.
