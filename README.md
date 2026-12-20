![PocketTrack 3.0 — Private finances. On-device intelligence.](docs/PocketTrack-banner.png)

PocketTrack is a native, offline-first iOS personal finance application combining intelligent expense tracking, interactive financial analytics and on-device large language models.

[![Swift](https://img.shields.io/badge/Swift-5.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI_%2B_Metal-0A84FF?style=flat-square)](https://developer.apple.com/xcode/swiftui/)
[![Platform](https://img.shields.io/badge/iOS-27.2_SDK-1C1C1E?style=flat-square&logo=apple)](https://developer.apple.com/ios/)
[![Version](https://img.shields.io/badge/Version-3.0.0-10B981?style=flat-square)](./RELEASE_NOTES_v3.0.md)
[![Offline AI](https://img.shields.io/badge/AI-100%25_On--Device_GGUF-059669?style=flat-square)](#-on-device-ai-architecture)
[![Privacy](https://img.shields.io/badge/Privacy-Zero_Cloud_%C2%B7_Local_Only-065F46?style=flat-square)](#-privacy-and-security)

---

**Open-source Swift package** · [SpokenINR](Packages/SpokenINR) extracts rupee amounts from English, Hindi and Marathi text. The [MIT license](Packages/SpokenINR/LICENSE) applies only to that standalone package. [PocketTrack 3.0 release](https://github.com/P9049371134/PocketTrack/releases/tag/v3.0.0)

## Inside PocketTrack

These screens use sample data. December spending totals ₹14,950 across 50 expenses. Explore the breakdown by category, then see how spending varies by day.

| Home | December reports | Spending rhythm |
| :---: | :---: | :---: |
| [![Home](docs/screenshots/home.webp)](docs/screenshots/home.webp) | [![December reports](docs/screenshots/december-reports.webp)](docs/screenshots/december-reports.webp) | [![Spending rhythm](docs/screenshots/spending-rhythm.webp)](docs/screenshots/spending-rhythm.webp) |

| Quick actions | Transactions | Friends |
| :---: | :---: | :---: |
| [![Quick actions](docs/screenshots/quick-actions.webp)](docs/screenshots/quick-actions.webp) | [![Transactions](docs/screenshots/transactions.webp)](docs/screenshots/transactions.webp) | [![Friends](docs/screenshots/friends.webp)](docs/screenshots/friends.webp) |

| Light mode | Cashflow | Spending behaviour |
| :---: | :---: | :---: |
| [![Light mode](docs/screenshots/light-mode.webp)](docs/screenshots/light-mode.webp) | [![Cashflow](docs/screenshots/cashflow.webp)](docs/screenshots/cashflow.webp) | [![Spending behaviour](docs/screenshots/spending-behaviour.webp)](docs/screenshots/spending-behaviour.webp) |

## 1. Overview

PocketTrack is built from the ground up for people who want deep visibility into their personal finances without sending bank amounts, receipts, friend balances, or financial questions to external servers.

Every ledger entry, receipt scan, multilingual voice capture, chart aggregation, password-encrypted backup, and LLM reasoning pass executes locally inside the app sandbox using `Decimal` financial arithmetic and isolated personal-vs-friend accounting.


---

## 2. What's New in V3

PocketTrack `3.0` (**Emerald Intelligence**, Build `3`) introduces a ground-up visual, analytical, voice, and AI reliability overhaul:

- **Emerald Intelligence Design & EmeraldPocket Identity:** Dark-first Midnight Canvas (`#070B12`) with Warm Porcelain Light Mode (`#F5F4F0`), adaptive SF Pro and serif editorial typography, `EmeraldPocket` standard/dark/tinted app icons, and centered adaptive `LaunchScreen.storyboard`.
- **Emerald Plasma & Emerald Silk:** Procedural Metal fragment shader (`EmeraldPlasmaMetalRenderer`), layered `EmeraldSilkView`, floating quick-action **Emerald Orb** with quarter-circle radial menu, and 7-state Intelligence Core (`EmeraldCoreView`) with adaptive `30 / 24 / 12 FPS` and static thermal/power scaling.
- **Interactive Reports & Spending Rhythm Calendar:** Interactive `SectorMark` spending ring, scrubbable daily & cumulative Swift Charts, period-over-period fairness guards, **Spending Rhythm** heatmap calendar, and `Explore with Intelligence` context handoffs.
- **Multilingual Voice Capture & Atomic Multi-Transaction Extraction:** On-device speech capture supporting English, Indian numbering (`lakh`, `crore`, `paise`), Hindi/Hinglish, and Romanized Marathi numbers, parsing multiple transactions from a single utterance and committing them atomically.
- **Hardened Offline AI & Security:** Scoped conversation/generation cancellation, sharper semantic financial tool routing, App Lock gating across background App Intents, and hardened CSV formula neutralization.

---

## 3. Key Features

- **Personal Income & Expense Ledger:** Pure `Decimal` totals (`Net Cashflow = Personal Income − Personal Expenses`), UPI vs. Cash tracking, receipt attachments with pinch-to-zoom, and archived-category history preservation.
- **Isolated Friend Ledger & Settlements:** Tracks receivables, payables, partial/full repayments, and advances completely outside personal spending totals and budgets.
- **Overall & Category Monthly Budgets:** Live spent, remaining, daily-allowance projections, and on-device `80%` / `100%` local notifications.
- **Unified Quick & Smart Entry:** One-tap Quick Add, natural-language Smart Add, Vision receipt OCR review, Voice Capture batch review, and explicit-confirm AI drafts.
- **Native iOS Ecosystem:** Six WidgetKit Home & Lock Screen widgets, App Intents & Siri Shortcuts (`pockettrack://`), Face ID / passcode App Lock, App Switcher privacy shielding, and formula-safe CSV exports.

---

## 4. On-Device AI Architecture

`PocketTrack` embeds local `llama.cpp` via the local `LlamaRuntime` Swift package (`Packages/LlamaRuntime`). Queries are routed deterministically before any LLM token generation occurs:

```mermaid
flowchart TD
    U["User Prompt / Reports Shortcut"] --> R["AIRequestRouter & Semantic Query Resolver"]
    R -->|"Greeting or Chat Mode"| G["Isolated General Conversation (No DB Access)"]
    R -->|"Financial / Planning Intent"| P{"Privacy & App Lock Check"}
    P -->|"Locked or Financial Access Off"| B["Explicit Blocked Notice"]
    P -->|"Authorized"| T["AIToolRegistry (SwiftData Decimal Aggregations & Charts)"]
    T -->|"Verified JSON Snapshot"| C["AIContextBuilder & Token Budgeting"]
    C -->|"Optional Synthesis"| E["LlamaCppEngine (Metal / CPU · Qwen / Llama GGUF)"]
    E --> V["AIResponseValidator (Numeric & Grounding Check)"]
    V --> O["Reply + Native Swift Charts + Explicit-Confirm Drafts"]
```

---

## 5. Privacy and Security

- **100% Offline Core:** Zero third-party analytics SDKs, zero advertising identifiers (`PrivacyInfo.xcprivacy`), and zero external AI API keys. Network requests happen *only* if you explicitly trigger a curated GGUF model download inside local model settings.
- **AES-256-GCM Encrypted Backups:** Password-protected backups derive keys using **PBKDF2-HMAC-SHA256** (`310,000` default iterations) with AEAD authentication, graph consistency validation, attachment path traversal checks, and full rollback on failure.
- **Biometric App Lock & Switcher Shield:** `LocalAuthentication` protects in-app screens, covers sensitive balances on background/app-switcher transitions, stops microphone capture cleanly, unloads active LLM memory, and gates background Shortcuts execution (`LogTransactionIntent`, `FriendAppEntityQuery`).
- **Privacy Masking & Sanitized Diagnostics:** Toggle global balance masking (`₹••••`) across views and charts; AI diagnostic exports strip prompts, notes, merchant names, and monetary figures.

---

## 6. Emerald Intelligence Design System

- **Dual Art-Directed Palettes:** Midnight Navy & Emerald (`#34D399`) Dark Mode paired with Warm Porcelain (`#F5F4F0`) Light Mode, customizable in **Settings → Appearance & Motion** (`Emerald Silk`, `Midnight Aurora`, or `Aurora Silk`).
- **Adaptive Rendering Engine:** `AmbientMotionGate` and `EmeraldPlasmaPolicy` automatically scale visual frame rates (`30 FPS` nominal, `24 FPS` fair thermal, `12 FPS` serious thermal, `static` on critical thermal, Reduce Motion, Low Power Mode, or background) without impeding 60Hz scroll and gesture responsiveness.

---

## 7. Voice Capture Examples

Voice Capture uses Apple's on-device Speech recognizer (`requiresOnDeviceRecognition = true`) paired with `SpokenNumberNormalizer` and `VoiceTransactionExtractor`:

| Spoken Utterance | Extracted Structured Preview |
| :--- | :--- |
| *"I spent hundred rupees on tea"* | Expense · `₹100` · Food & Dining |
| *"I spent one hundred on food and fifty on petrol"* | 1. Expense `₹100` (Food & Dining) · 2. Expense `₹50` (Transport) |
| *"Maine petrol ke liye do sau rupaye diye"* | Expense · `₹200` · Transport |
| *"Mi shambhar rupaye tea var kharch kele"* | Expense · `₹100` · Food & Dining |
| *"Received two fifty from a friend"* | Flags `"two fifty"` uncertainty (`250` vs `2.50`) for review before saving |

All extracted rows open in an editable review sheet and persist inside a single atomic `ModelContext.save()` transaction—never auto-saving partial speech results.

---

## 8. Receipt Scanning

- Powered offline by Apple Vision (`VNRecognizeTextRequest`, accurate level) and VisionKit document scanning (`VNDocumentCameraViewController`) plus Photos library import.
- Parses receipt totals, merchants, dates, UPI/Cash methods, and blocked/failed payment status warnings into an editable confirmation draft with historical category suggestions.

---

## 9. Financial Analytics

- **Interactive Category Spending Ring:** Tap segments to isolate categories, inspect exact amounts and shares, and drill into matching transactions.
- **Spending Rhythm Heatmap:** Visualizes daily spending intensity (`No-spend days`, `Highest day`, `Average daily spend`, and `Weekday vs. Weekend` split) while excluding future dates from completed no-spend counts.
- **Period Comparison Discipline:** Incomplete elapsed windows (e.g., Dec 1–17 vs. Nov 1–17) compare matching day spans without fabricating percentage changes on zero-spending baselines.

---

## 10. Technology Stack

- **Frameworks & UI:** SwiftUI, `@Observable`, Swift Charts, Metal / MetalKit, PhotosUI, VisionKit
- **Persistence & Security:** SwiftData (`cloudKitDatabase: .none`), CryptoKit (`AES.GCM`), CommonCrypto (`PBKDF2`), LocalAuthentication
- **On-Device ML & Media:** Local `LlamaRuntime` package (`llama.xcframework`), Vision, Speech (`SFSpeechRecognizer`), AVFAudio (`AVAudioEngine`)
- **Extensions & Testing:** WidgetKit (`PocketTrackWidgets`), AppIntents, UserNotifications, Swift Testing (`@Suite` / `@Test`)

---

## 11. Project Architecture

- `PocketTrack/` — Main iOS app sources (`Models`, `Services`, `ViewModels`, `Views`, `Theme`, `AppIntents`, `Shared`, `AI/`)
- `PocketTrackWidgets/` — Six WidgetKit Home Screen and Lock Screen widgets sharing `PocketTrack/Shared/`
- `PocketTrackAILab/` — Isolated sandbox entitlements for `PocketTrack AI Lab`
- `PocketTrackTests/` — Deterministic unit, persistence, security, reports, voice, widget, and AI lifecycle test suites
- `Packages/LlamaRuntime/` — Local Swift package wrapping `llama.xcframework` (`ios-arm64`, `ios-arm64_x86_64-simulator`, `macos-arm64_x86_64`)

---

## 12. Requirements

- **macOS & Xcode:** Xcode supporting iOS SDK `27.2` (matching `IPHONEOS_DEPLOYMENT_TARGET = 27.2` in `PocketTrack.xcodeproj/project.xcproj`).
- **Apple Silicon Device:** Recommended physical iPhone with `6 GB+` RAM for smooth `2B–4B` local GGUF inference. Metal GPU offload runs on physical hardware; iOS Simulator uses CPU execution.
- **Apple Developer Account:** Optional for Simulator builds; required only for installing on physical hardware or enabling shared App Group widgets.

---

## 13. Installation

1. Clone this repository:
   ```bash
   git clone https://github.com/P9049371134/PocketTrack.git
   cd PocketTrack
   ```
2. Open `PocketTrack.xcodeproj` in Xcode.
3. Wait for Xcode to resolve the local `Packages/LlamaRuntime` Swift package automatically.
4. Select the **`PocketTrack`** scheme and an iOS Simulator destination (e.g., `iPhone 17`), then press **Cmd + R**.

---

## 14. Xcode Signing Configuration

All personal signing team IDs and reverse-DNS bundle identifiers have been replaced with generic `com.example.*` placeholders in the public repository.

- **Simulator Builds:** Build and run out of the box without any personal Apple Developer Team selected.
- **Physical Device Builds:** Update identifiers across these locations before signing with your own Apple Development Team:
  1. `PocketTrack.xcodeproj/project.xcproj`: Replace `com.example.PocketTrack`, `com.example.PocketTrack.widgets`, `com.example.PocketTrack.ailab`, `com.example.PocketTrackTests`, and set your `DEVELOPMENT_TEAM`.
  2. `Info.plist` & `Info-AILab.plist`: Update `CFBundleURLName` (`com.example.PocketTrack.quickadd` / `com.example.PocketTrack.ailab.quickadd`).
  3. `PocketTrack/Shared/AppRuntimeIdentity.swift` & `WidgetSharedConfiguration.swift`: Match your custom bundle IDs and App Group identifier.
  4. **URL Scheme Collision Note:** Custom schemes `pockettrack://` and `pockettracklab://` are kept functional out of the box. If you redistribute another app alongside PocketTrack on the same device, change `CFBundleURLSchemes` and `AppRuntimeIdentity.urlScheme` to unique schemes to avoid OS URL-routing collisions.

---

## 15. Widget and App Group Setup

To share live aggregate snapshots between the app and `PocketTrackWidgets` on a physical device:

1. Register a unique App Group in your Apple Developer portal (replacing `group.com.example.PocketTrack`).
2. Update `com.apple.security.application-groups` inside `PocketTrack/PocketTrack.entitlements` and `PocketTrackWidgets/PocketTrackWidgets.entitlements`.
3. Update `WidgetSharedConfiguration.appGroupIdentifier` in `PocketTrack/Shared/WidgetSharedConfiguration.swift`.

---

## 16. Local AI Model Setup

No `.gguf` weights are bundled in this repository. After launching PocketTrack:

1. Navigate to **Settings → PocketTrack Intelligence → Manage Local Models** (or open Setup inside the **AI** tab).
2. Download a curated open-weight model over HTTPS or import a `.gguf` file via the iOS Files app:
   - **`Qwen 3.5 2B Instruct`** (`Qwen3.5-2B-Q4_K_M.gguf`, ~1.28 GB) — recommended hybrid DeltaNet model supporting `8K–16K` context efficiently on `6 GB` RAM devices.
   - **`Qwen 3 4B Instruct (2507)`** (`Qwen3-4B-Instruct-2507-Q4_K_M.gguf`, ~2.50 GB) — dense higher-reasoning model (`2K–4K` recommended on `6 GB` iPhones).
   - **Additional references in `AIModelCatalog.swift`:** `Qwen 3 1.7B Q8_0` and `Llama 3.2 3B Instruct Q4_K_M`.
3. Curated downloads verify **SHA-256** checksums before activation. Always review and comply with each upstream model's license.

---

## 17. Running Tests

Execute the deterministic test suites sequentially on an iOS Simulator:

```bash
xcodebuild test \
  -project PocketTrack.xcodeproj \
  -scheme PocketTrack \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -jobs 4 \
  -parallel-testing-enabled NO \
  -maximum-concurrent-test-simulator-destinations 1 \
  -skip-testing:PocketTrackTests/PocketTrackAIRealInferenceTests \
  -skip-testing:PocketTrackTests/PerformanceBenchmarkTests \
  -skip-testing:PocketTrackTests/Phase821UIVerificationTests/renderPhase821SimulatorScreenshotsWhenRequested
```

To optionally run `PocketTrackAIRealInferenceTests` against your own local model weights, set `POCKETTRACK_EVAL_MODEL_PATH=/path/to/Qwen3.5-2B-Q4_K_M.gguf`.

---

## 18. Known Limitations

- **Regional Formatting Defaults:** Focused on INR (`₹`, `en_IN` grouping) and English / Hinglish / Romanized Marathi transaction expressions.
- **On-Device Memory Constraints:** Running `4B+` GGUF models alongside complex UI sessions on `6 GB` devices can trigger iOS thermal/memory guards; PocketTrack automatically caps contexts or unloads idle models to avoid Jetsam crashes.
- **Offline Speech Assets:** On-device Speech Recognition requires the selected iOS dictation locale pack (such as `en-IN`) to be downloaded on the device.
- **Backup Scope:** Encrypted JSON backups preserve financial records, categories, friends, friend ledger entries, budgets, and JPEG attachments, and intentionally omit downloaded `.gguf` weights, AI chat history, and app `UserDefaults`.

---

## 19. Feedback and Issue Reporting

I built PocketTrack to explore how private, on-device AI can improve everyday personal finance. I would love to hear your feedback on the interface, performance, offline AI capabilities and overall experience.

If you find a bug or have a feature suggestion, please open a GitHub issue.

- **Contribute:** See [`CONTRIBUTING.md`](./CONTRIBUTING.md) before opening pull requests.
- **Security Issues:** Never file public issues for vulnerabilities or attach real financial records—use **GitHub Private Vulnerability Reporting** detailed in [`SECURITY.md`](./SECURITY.md).

---

## 20. Third-Party Licenses

- **`llama.cpp` Runtime (`Packages/LlamaRuntime`):** Copyright (c) 2023–2026 The ggml authors. Licensed under the **MIT License** — full notice preserved in [`Packages/LlamaRuntime/LICENSE`](Packages/LlamaRuntime/LICENSE).
- **Upstream Model References:** `Qwen3.5-2B`, `Qwen3-4B-Instruct-2507`, and `Qwen3-1.7B` are published under the Apache 2.0 License; `Llama-3.2-3B-Instruct` is published under the Llama 3.2 Community License. PocketTrack is an independent project and is not affiliated with Apple, OpenAI, Hugging Face, Alibaba/Qwen, Meta, or ggml authors.

---

## 21. Application Copyright

The standalone [SpokenINR package](Packages/SpokenINR) has its own [MIT license](Packages/SpokenINR/LICENSE). Its license covers only the files under `Packages/SpokenINR/`.

All PocketTrack application source code, UI designs, custom shaders, and branding assets outside that package and third-party dependencies remain **Copyright © 2026 PocketTrack Author. All Rights Reserved.** No general open-source license grant or commercial redistribution right is conveyed by this public developer release unless explicitly granted in writing.
