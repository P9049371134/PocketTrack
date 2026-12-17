# Security Policy

PocketTrack is designed as a 100% offline-first personal finance application with local SwiftData storage, local biometric/passcode App Lock, password-protected AES-256-GCM backups, and strictly on-device speech, OCR, and LLM execution.

---

## Supported Versions

| Version | Security Support Status |
| :--- | :--- |
| `3.0.x` (`v3.0.0`) | Supported |
| `< 3.0` | Unsupported (upgrade recommended) |

---

## Reporting a Vulnerability Privately

**GitHub Private Vulnerability Reporting is enabled on this repository.**

Please **do NOT** open a public GitHub issue or discussion for suspected security vulnerabilities, privacy leaks, backup/encryption weaknesses, App Lock bypasses, or database corruption risks.

Instead, submit a confidential report directly via GitHub Security Advisories:

- **Direct Advisory Form:** [https://github.com/P9049371134/PocketTrack/security/advisories/new](https://github.com/P9049371134/PocketTrack/security/advisories/new)
- **Navigation Path:** Open **Security → Advisories → Report a vulnerability** on the repository page.

---

## What to Include (Using Synthetic Data Only)

- PocketTrack version & build number, iOS version, and device model
- Clear reproduction steps or affected file/component paths
- Security or data-integrity impact assessment

**Important:** Never attach personal SQLite stores, real financial backups, receipt images, or private AI conversation exports to any security report.
