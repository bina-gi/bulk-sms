# Bulk SMS

Offline-first **Dual-SIM Bulk SMS** Android application built with **Flutter 3.32.8** (pinned via FVM), **Riverpod**, **SQLite**, and a custom **Kotlin** `SmsManager` + `ForegroundService` bridge (`com.bulksms.app`).

---

## Core Capabilities

- **CSV & Excel (`.xlsx`) Import:** Background Dart `Isolate` parsing with BOM/CRLF/quote handling, numeric/scientific-notation float preservation, 5-row header preview, column mapping, duplicate handling (`Skip` or `Update`), and single-transaction batch insertion.
- **Contact Directory:** Live search, tag and import-batch filter chips, add/edit validation, soft archiving (`deleted_at` preserved so campaign history remains intact), batch archive, and persistent multi-selection across filters.
- **Multi-Message Composer:** Sequenced 1..N messages per campaign with live GSM-7 (160/153) & UCS-2 (70/67) segment counting, `{name}` personalization, SIM 1 / SIM 2 / Alternate SIM selection, configurable `1s–30s` delay, and daily allowance checks.
- **Sending Queue & Recovery:** Single active queue enforced by `QueueEngine`, `>= 2.5s × segments` throttling alongside configured delay, 500-attempt local daily cap, 30s native `TIMEOUT` guard, crash recovery (`failed`/`INTERRUPTED` + Resume/Cancel prompt), and clean shutdown on task swipe-away (`START_NOT_STICKY`).
- **Reporting & Exports:** Live progress counters, `Successful` / `Unsuccessful` / `Pending` tabs, manual retry (with optional SIM switch and duplicate-send warning for `TIMEOUT`/`INTERRUPTED`), campaign history, and formula-safe UTF-8 BOM `.csv` export.
- **Settings & Safety:** Default delay, permission status & settings shortcut, daily usage gauge (`N / 500`), read-only SQLite database backup export, and typed-confirmation data wipe.

---

## Platform & Product Constraints

- **Platform:** Android only (`minSdk 23`, `targetSdk 35`, `compileSdk 35`) — no iOS, no backend.
- **Toolchain:** Flutter `3.32.8` via FVM (`fvm flutter`, `fvm dart`), Java 17 in CI.
- **Phone Format:** Ethiopian numbers only (`+251` followed by 9 digits starting with `9` or `7`).
- **Daily Cap:** Maximum 500 SMS send attempts per local calendar day (including retries).

---

## Documentation

- [System Specification](docs/SPEC.md)
- [Architectural & Product Decisions](docs/DECISIONS.md) (overrides `SPEC.md` on conflicts)
- [Build & Release Signing Guide](docs/BUILD.md)
- [v1.0.0 Verification & Test Report](docs/TEST_REPORT.md)

---

## Development & Verification Commands

```bash
# Install exact dependencies
fvm flutter pub get

# Format, static analysis, and unit/widget tests
fvm dart format --set-exit-if-changed .
fvm flutter analyze
fvm flutter test

# Native Kotlin JVM unit tests
cd android && ./gradlew :app:testDebugUnitTest --console=plain

# Release APKs (split-per-ABI + universal)
fvm flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
fvm flutter build apk --release --target-platform android-arm,android-arm64
```
