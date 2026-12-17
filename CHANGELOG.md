# Changelog

All notable public changes in **PocketTrack**.

---

## [3.0.0] — Emerald Intelligence — 2026-12-17

### Added
- **Emerald Intelligence Visual System:** Dark-first Midnight Canvas (`#070B12`) palette and Warm Porcelain (`#F5F4F0`) Light Mode, editorial serif + rounded/tabular numeral hierarchy, and customizable **Appearance & Motion** preferences (`Emerald Silk`, `Midnight Aurora`, `Aurora Silk`, intensity tiers, and tactile haptics).
- **EmeraldPocket App Icon & Launch Screen:** Standard, Dark, and Tinted app icon appearances with centered `LaunchScreen.storyboard` (`EmeraldPocketLaunchLogo` and adaptive `LaunchCanvas`).
- **Procedural Metal Emerald Plasma & Living Controls:** `EmeraldPlasmaMetalRenderer` fragment shader, unified multi-state `EmeraldPlasmaView` & `EmeraldCoreView`, layered `EmeraldSilkView`, and floating **Emerald Orb** with single-tap Quick Capture and continuous quarter-circle radial menu.
- **Adaptive Thermal & Power Motion Policy:** `AmbientMotionGate` and `AmbientRuntimeObserver` scale frame rates (`30 / 24 / 12 FPS` or static) dynamically based on thermal state, Low Power Mode, Reduce Motion/Transparency, visibility, and local LLM inference.
- **Interactive Financial Reports & Spending Rhythm:** Rebuilt Reports tab with interactive `SectorMark` spending ring, scrubbable daily and cumulative Swift Charts, period-equivalent baseline comparison, and **Spending Rhythm** monthly calendar heatmap.
- **Multilingual Voice Capture & Multi-Transaction Extraction:** On-device Speech capture supporting English, Indian numeric conventions (`lakh`, `crore`, `paise`), Hindi/Hinglish, and Romanized Marathi numbers, parsing multiple transactions from a single recording into an editable atomic batch review.
- **Async Audio & Concurrency Safety:** Off-main-thread `AVAudioSession` activation/deactivation (`VoiceAudioSessionCoordinator`), shared exclusive microphone ownership (`MicrophoneOwnershipController`), and iOS 27 audio deactivation/resumption observers.
- **Public Community Templates & Documentation:** Added `CHANGELOG.md`, `RELEASE_NOTES_v3.0.md`, `CONTRIBUTING.md`, `SECURITY.md`, and `.github/ISSUE_TEMPLATE/` developer forms.

### Improved & Fixed
- **Reports-to-AI Shortcut Handoff:** Preserves active reporting periods and category filters cleanly in the AI composer without triggering unrequested model loads.
- **Offline AI Conversation Lifecycle & Tool Selection:** Fenced active turns by generation ID, conversation ID, and authorization revision; strengthened semantic routing for largest-expense queries, category spending breakdowns, and filtered category sums; purged loaded model context immediately when privacy permissions tighten.
- **AppIntents, CSV & Friend Ledger Hardening:** Enforced App Lock gating inside `FriendAppEntityQuery`, hardened CSV spreadsheet formula neutralization for leading whitespace and newlines, and fixed cross-friend exclusion in `FriendLedgerService.baselineBalance(for:excluding:)`.

---

## [2.0] — Initial Public Release — 2026-12-16

- Initial public release of PocketTrack featuring SwiftData offline storage, friend-ledger isolation, Vision receipt OCR, Smart Add, WidgetKit home/lock screen widgets, Face ID app lock, encrypted AES-GCM JSON backups, and local `llama.cpp` GGUF financial AI assistance.
