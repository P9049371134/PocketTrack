# Contributing to PocketTrack

Thank you for your interest in **PocketTrack**! Whether you are reporting an issue, suggesting UI/UX refinements, testing on-device GGUF inference performance, or submitting code improvements, your feedback helps make offline-first personal finance better.

---

## Privacy First — Before Opening an Issue or PR

Please **NEVER** upload or commit:
- Real personal financial transactions, bank statements, UPI IDs, or balances
- Real friend names, phone numbers, or receipt images
- Personal `.pockettrackbackup` encrypted/plaintext backups or SQLite/SwiftData stores
- AI chat exports containing personal financial data
- Signing certificates, `.mobileprovision` files, Apple Team IDs, API keys, or `.gguf` weights

Use synthetic sample amounts and descriptions cleanly whenever illustrating bugs or test cases.

---

## Opening Issues

Use the structured GitHub Issue Templates in `.github/ISSUE_TEMPLATE/`:
- **Bug Report**
- **Feature Request**
- **UI / UX Feedback**
- **Offline AI Response Issue**
- **Installation or Build Issue**

If you believe you found a security vulnerability or data leak risk, **do not open a public issue**—follow the private reporting workflow in [`SECURITY.md`](./SECURITY.md).

---

## Working on SpokenINR

[SpokenINR](Packages/SpokenINR) is a standalone Swift package. Changes under `Packages/SpokenINR/` are contributed under its [MIT license](Packages/SpokenINR/LICENSE). Keep parser changes independent of app code, private data and branding.

1. Use a topic branch from `main`. For a parsing bug, include one synthetic phrase and a regression test.
2. Run `swift test --package-path Packages/SpokenINR` from the repository root. Package-only changes need no iOS simulator.
3. Include your Swift version, test output and any changes to supported phrases in the pull request. Use the [parser issue form](https://github.com/P9049371134/PocketTrack/issues/new?template=spoken_inr.yml) to report problems.

## PocketTrack app development workflow

1. Fork this repository and create a topic branch from `main`.
2. Configure local Simulator testing or your own reverse-DNS bundle identifiers / signing team as outlined in [`README.md`](./README.md) (**never** commit your personal `DEVELOPMENT_TEAM` or signing artifacts).
3. Keep all financial calculations in `Decimal`, maintain strict isolation between personal cashflow and friend ledger records, and add focused unit tests in `PocketTrackTests/`.
4. Run the deterministic test suite sequentially before opening a Pull Request:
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

---

## Licensing Notice

Contributions submitted for upstream PocketTrack should be original work. Third-party runtime code in `Packages/LlamaRuntime` remains governed by its upstream MIT license ([`Packages/LlamaRuntime/LICENSE`](Packages/LlamaRuntime/LICENSE)). Only the standalone parser in `Packages/SpokenINR/` is released by the project under MIT. PocketTrack application source code and branding remain **All Rights Reserved**.
