# PocketTrack

**PocketTrack** is a native, offline-first personal finance and friend-ledger iOS application built with **SwiftUI**, **SwiftData**, and an **on-device local LLM agent powered by `llama.cpp`**.

Designed specifically around **INR (`₹`)** workflows, PocketTrack keeps personal cashflow strictly separated from shared friend balances, provides offline Vision OCR receipt scanning and multilingual natural-language entry, and includes a private on-device AI assistant that runs entirely without cloud APIs.

---

## Key Features

### Personal Cashflow & Budgeting
- **Personal Income & Expense Tracking:** Strict `Decimal`-based accounting (`INRFormatter`, `DecimalAmountParser`) with UPI vs. Cash payment-method tracking.
- **Custom Category System:** Pre-seeded categories plus custom creation, editing, 75+ searchable SF Symbols, custom colors, drag-to-reorder sorting, archiving, restoration, and dual Expense/Income categorization.
- **Monthly & Category Budgets:** Overall monthly and per-category spending limits with on-device **80% and 100%** local threshold notifications.
- **Visual Analytics (`Swift Charts`):** Daily, weekly, monthly, and custom period breakdowns across categories, income vs. expense comparisons, and UPI/Cash rails.

### Friend Ledger Isolation
- Track lending, borrowing, settlements, and repayments (`Receivable`, `Payable`, `Repayment From Friend`, `Repayment To Friend`) separately from personal income and expenses so loans never distort spending totals or budgets.
- Supports partial repayments, optional excess-as-advance behavior, avatars, and isolated CSV exports.

### Intelligent Offline Entry
- **Offline Receipt & UPI Screenshot Scanner (`Vision` & `VisionKit`):** On-device OCR parses merchants, amounts, dates, invoice numbers, and payment methods from physical receipts (`VNDocumentCameraViewController`) or Photos, suggests categories from historical patterns, detects duplicates, and opens an editable review sheet without ever auto-saving.
- **Smart Natural-Language Entry (`Smart Add`):** Offline phrase parser supporting English, Romanized Hindi, and Romanized Marathi (e.g., *"Spent 250 on lunch using UPI"*, *"Gave friend 500 as a loan"*) that builds reviewable personal or friend-ledger drafts.

### Fully Offline AI Financial Assistant (`PocketTrack AI`)
- **Genuine On-Device Inference (`llama.cpp`):** Runs quantized `.gguf` open-weight models directly on iPhone (Metal GPU acceleration on physical Apple Silicon devices with automatic CPU fallback).
- **Tool-Calling Agent Architecture (`AIAgentController`, `AIRequestRouter`):** Resolves natural-language financial queries, multi-step planning scenarios, category inventories, spending anomaly checks, recurring charge detection, native Swift Charts generation, and savings forecasts.
- **Deterministic Grounding & Guardrails (`AIResponseValidator`):** Reconciles generated financial numbers against queried SwiftData tool results, enforces exact `Net Cashflow = Income - Expenses` invariants, distinguishes recorded actuals from hypothetical forecasts, and suppresses ungrounded outputs.
- **Long-Context & Three-Layer Memory:** Architecture-aware KV-cache estimation (Gated DeltaNet hybrid vs. dense transformer), Q8_0/F16 cache precision, progressive device calibration (`2K–32K`), prefix-cache reuse, BM25 history retrieval, and progressive conversation summarization.
- **Atomic Draft Confirmations:** Draft transactions or monthly budget proposals created by the AI always require explicit user confirmation and record an atomic `AICommittedActionRecord` inside SwiftData.

### Native iOS Integrations & Security
- **Home Screen & Lock Screen Widgets (`WidgetKit`):** Six native widgets powered by shared App Group snapshots with configurable privacy controls to hide amounts on Lock/Home screens.
- **Siri & Apple Shortcuts (`AppIntents`):** Quick Add, Smart Add, and confirmed logging workflows plus deep-link routing (`pockettrack://`).
- **Biometric & Encrypted Data Protection:** Face ID / device passcode app lock (`LocalAuthentication`), app-switcher privacy overlay, and password-protected **AES-GCM + PBKDF2** encrypted JSON backups with relationship-graph validation, restore previews, and duplicate prevention.

---

## Screenshots (Synthetic Sample Data)

All screenshots below were captured on iOS Simulator using purely synthetic sample records:

| Home (Dark) | Home (Light) | Reports | PocketTrack AI |
| :---: | :---: | :---: | :---: |
| ![Home Dark](docs/screenshots/home_dark.png) | ![Home Light](docs/screenshots/home_light.png) | ![Reports Dark](docs/screenshots/reports_dark.png) | ![PocketTrack AI](docs/screenshots/ai_assistant_dark.png) |

---

## Technology Stack

- **UI & Visualization:** SwiftUI, Swift Charts, PhotosUI, VisionKit
- **Persistence:** SwiftData (strictly local store; CloudKit disabled)
- **On-Device ML & Vision:** Local `LlamaRuntime` Swift package wrapping `llama.cpp` (`XCFramework` supporting `ios-arm64`, `ios-arm64_x86_64-simulator`, `macos-arm64_x86_64`), Apple Vision (`VNRecognizeTextRequest`)
- **System Integration:** WidgetKit, AppIntents, UserNotifications, Speech / AVFoundation (on-device dictation)
- **Security:** `CryptoKit` (AES-GCM encrypted backups), `LocalAuthentication` (Face ID / passcode)

---

## Offline AI Architecture

```
User Prompt
   │
   ▼
AIRequestRouter ──► General / Chat Mode ──► Isolated General Prompt (No DB Read)
   │
   ▼ Financial / Planning Intent (requires permission & unlocked app)
AIToolRegistry (SwiftData Queries · Forecasting · Planning · Native Charts)
   │
   ▼ Authoritative Grounding Facts + Calibrated Budget (AIContextBuilder)
LlamaCppEngine (Metal / CPU · Qwen 3.5 Hybrid or Dense GGUF)
   │
   ▼
AIResponseValidator (Numeric Reconciliation · Sign Check · Chart Deduplication)
   │
   ▼
Rendered Narrative + Interactive Charts + Explicit-Confirm Draft Cards
```

---

## Privacy & Security Design

- **100% Offline Core:** Zero third-party analytics SDKs, zero tracking domains (`PrivacyInfo.xcprivacy`), and zero external AI API keys. Network access is used solely if the user explicitly initiates an optional GGUF model download in Setup.
- **Granular AI Boundaries:** Users can toggle financial data access, draft preparation, biometric unlock requirements, ephemeral chats, and diagnostic exports. Diagnostic logs strip raw merchants, amounts, and account metadata.
- **Safe Persistence:** Failed database saves roll back pending inserts without deleting or resetting user databases, and attachment cleanup aborts if reference queries fail.

---

## Developer Setup & Installation

### Requirements
- **Xcode:** Xcode with iOS 27.2 SDK (matching `IPHONEOS_DEPLOYMENT_TARGET = 27.2` in `PocketTrack.xcodeproj/project.xcproj`).
- **Apple Device:** Physical iPhone with Apple Silicon (6 GB+ RAM recommended for 2B–4B GGUF models; Metal offload runs on physical hardware, while Simulator falls back cleanly to CPU).

### Configuring Signing, Bundle IDs & App Groups
Personal signing configuration and bundle identifiers have been removed from this public repository. Before running on a physical device or using WidgetKit App Groups:

1. Open `PocketTrack.xcodeproj` in Xcode.
2. Replace `com.example.PocketTrack` (`com.example.PocketTrack.widgets`, `com.example.PocketTrack.ailab`) with your own unique reverse-DNS bundle identifiers across:
   - Target build settings in `PocketTrack.xcodeproj/project.xcproj`
   - `Info.plist` (`CFBundleURLName`) and `Info-AILab.plist`
   - `PocketTrack/Shared/AppRuntimeIdentity.swift`
   - `PocketTrack/Shared/WidgetSharedConfiguration.swift`
3. Replace `group.com.example.PocketTrack` with your own registered **App Group** identifier in:
   - `PocketTrack/PocketTrack.entitlements`
   - `PocketTrackWidgets/PocketTrackWidgets.entitlements`
   - `PocketTrack/Shared/WidgetSharedConfiguration.swift`
4. Select your **Apple Development Team** under **Signing & Capabilities** for `PocketTrack`, `PocketTrackWidgets`, and (optionally) `PocketTrack AI Lab`.

### Schemes
- **`PocketTrack`**: Main application, WidgetKit extension, and unit test host (`PocketTrackTests`).
- **`PocketTrack AI Lab`**: Isolated sandbox target with separate storage (`ailab.store`), separate defaults suite, and no App Group entitlement so experiments never touch production records.

---

## Model Download & Import Instructions

PocketTrack **does not bundle `.gguf` weights** inside the repository. After launching the app, open **PocketTrack AI → Offline Model Setup**:

1. **Recommended everyday model:** `Qwen 3.5 2B Instruct` (`Qwen3.5-2B-Q4_K_M.gguf`, ~1.28 GB) — hybrid Gated DeltaNet architecture supporting `8K–16K` context efficiently on 6 GB iPhones.
2. **Higher-reasoning dense alternative:** `Qwen 3 4B Instruct (2507)` (`Qwen3-4B-Instruct-2507-Q4_K_M.gguf`, ~2.50 GB) — recommended at `2K–4K` context on 6 GB devices.
3. **Additional curated options:** `Qwen 3 1.7B Q8_0` and `Llama 3.2 3B Instruct Q4_K_M` (check upstream Hugging Face repositories in `AIModelCatalog.swift`).

You can either download curated weights inside the app (verified via **SHA-256** and GGUF header inspection) or import a local `.gguf` file from the iOS Files app. Always review and comply with the upstream model license (e.g., Apache 2.0 for Qwen models, Meta Llama 3.2 Community License for Llama 3.2).

---

## Running Tests

Run deterministic unit tests (excluding the long-running real-model benchmark that requires external `.gguf` weights):

```bash
xcodebuild test \
  -project PocketTrack.xcodeproj \
  -scheme PocketTrack \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -skip-testing:PocketTrackTests/PocketTrackAIRealInferenceTests
```

To optionally run `PocketTrackAIRealInferenceTests`, supply your local model path via `POCKETTRACK_EVAL_MODEL_PATH=/path/to/Qwen3.5-2B-Q4_K_M.gguf`.

---

## Supported Functionality & Known Limitations

- **Supported Currency & Locales:** Optimized for INR (`₹`) formatting (`en_IN` grouping) and English / Romanized Hindi / Romanized Marathi transaction phrasing.
- **Hardware Memory Limits:** On 6 GB iOS devices, iOS Jetsam limits constrain simultaneous allocations; Qwen 3.5 2B (`Q8_0` KV cache at `8K` balanced profile) is tuned for sustained responsiveness, whereas dense 4B models require stricter context caps (`2K–4K`).
- **Simulator Inference:** Apple Simulator lacks physical Metal GPU parity for hybrid `llama.cpp` graphs; PocketTrack automatically falls back to CPU on Simulator.
- **OCR Accuracy:** Offline Apple Vision OCR performs cleanly on printed receipts and clear UPI payment screenshots, while handwritten or heavily skewed receipts may require manual review before saving.

---

## Third-Party Acknowledgments

- **[llama.cpp](https://github.com/ggml-org/llama.cpp)** (`ggml-org/llama.cpp`) — Local inference engine packaged in `Packages/LlamaRuntime` (`llama.xcframework`). Copyright (c) 2023–2026 The ggml authors. Licensed under the **MIT License** ([`Packages/LlamaRuntime/LICENSE`](Packages/LlamaRuntime/LICENSE)).
- **Curated Open-Weight Model References** (`Qwen3.5-2B`, `Qwen3-4B-Instruct-2507`, `Qwen3-1.7B`, `Llama-3.2-3B-Instruct`) — Referenced by URL only for user-initiated download or local `.gguf` import; weights are not distributed with this repository.

---

## Copyright & Licensing Status

- **Third-Party Runtime (`Packages/LlamaRuntime`):** MIT License (`Copyright (c) 2023-2026 The ggml authors`) — see [`Packages/LlamaRuntime/LICENSE`](Packages/LlamaRuntime/LICENSE).
- **PocketTrack Application Source Code:** No open-source license has been assigned yet (**All Rights Reserved** pending author license selection).
