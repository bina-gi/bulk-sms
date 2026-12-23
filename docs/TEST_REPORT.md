# Pre-Release Verification & Test Report (v1.0.0)

- **Branch:** `chore/15-release`
- **Target Version:** `1.0.0+1` (`com.bulksms.app`, `minSdk 23`, `targetSdk 35`, `compileSdk 35`)
- **Flutter / Dart SDK:** Flutter `3.32.8` / Dart `3.8.1` (pinned via FVM)
- **Status Summary:** Automated tests, static checks, release R8 shrinking, permission/logging audits, and debug-screen removal all **PASS**. Physical-device hardware/OS checks remain **UNTESTED** pending user confirmation on real Android devices before merging `develop` into `main` and tagging `v1.0.0`.

---

## 1. Automated Verification Results

| Check | Command | Result | Notes |
| :--- | :--- | :--- | :--- |
| Formatting | `fvm dart format --set-exit-if-changed .` | **PASS** | Ran before final docs commit (0 changes across 70 Dart files); re-verified on release branch |
| Static Analysis | `fvm flutter analyze` | **PASS** | `No issues found!` |
| Flutter / Dart Tests | `fvm flutter test --reporter expanded` | **PASS** | **124 tests passed**, 0 failed, 0 skipped (unit, DB/migration `sqflite_common_ffi`, parser/import, queue engine, controller, widget tests) |
| Kotlin JVM Unit Tests | `cd android && ./gradlew :app:testDebugUnitTest --console=plain` | **PASS** | **6 tests passed** (`ForegroundNotificationFormatterTest`: 2, `SmsPartAggregatorTest`: 4), 0 failed |
| Split Release APKs | `fvm flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64` | **PASS** | Built with R8 + resource shrinking enabled |
| Universal Release APK | `fvm flutter build apk --release --target-platform android-arm,android-arm64` | **PASS** | Built with R8 + resource shrinking enabled |

---

## 2. Release Artifact, Manifest & Security Audit

### APK Sizes (`build/app/outputs/flutter-apk/`)

| Artifact | Size (Exact Bytes) | Size (Human) |
| :--- | ---: | :--- |
| `app-armeabi-v7a-release.apk` | `15,574,322` | `15.6 MB` (`15M`) |
| `app-arm64-v8a-release.apk` | `18,184,786` | `18.2 MB` (`18M`) |
| `app-release.apk` (universal) | `33,302,116` | `33.3 MB` (`32M`) |

### Release Audit Checks

| Audit Item | Result | Verification Evidence |
| :--- | :--- | :--- |
| Manifest Permissions (`SPEC 5.4`) | **PASS** | Merged release manifest declares only `SEND_SMS`, `READ_PHONE_STATE`, `FOREGROUND_SERVICE`, `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`, `WAKE_LOCK` (plus AndroidX internal signature-level `DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION`). Zero `INTERNET`, `READ_EXTERNAL_STORAGE`, or `RECEIVE_BOOT_COMPLETED`. |
| Debug Screens Removed | **PASS** | Removed `lib/core/native/debug_sms_test_screen.dart`, `test/core/native/debug_sms_test_screen_test.dart`, and the `Debug SMS Test` tile/import from `lib/features/settings/screens/settings_screen.dart`. Verified zero references in `lib/` and `test/`. |
| Release Logging Audit | **PASS** | Audited `lib/` and `android/app/src/main/kotlin/` for `Log.`, `print(`, `debugPrint`, `println`: zero application log statements emit phone numbers, message bodies, or sensitive data. |
| R8 / ProGuard Shrinking | **PASS** | Enabled `isMinifyEnabled = true` and `isShrinkResources = true` in `android/app/build.gradle.kts` with `-keep class com.bulksms.app.** { *; }` in `android/app/proguard-rules.pro`. Verified `build/app/outputs/mapping/release/mapping.txt` preserves all `com.bulksms.app` entrypoints (`BulkSmsApplication`, `MainActivity`, `SmsForegroundService`, `SmsPlatformBridge`, `SmsDispatcher`, `SmsBroadcastBridge`, `MultipartSendTracker`, `SmsErrorMapper`, `ForegroundNotificationFormatter`). |
| APK Signature Verification (CI) | **UNTESTED** (local) | Unsigned/debug fallback locally because production keystore secrets live in GitHub Actions only. `ci.yml` and `release.yml` enforce `KEYSTORE_*` secrets on `develop`/`main`/`v*` tags and verify v1 + v2 signatures via `apksigner`. |

---

## 3. Compliance Matrix (`SPEC.md` & `DECISIONS.md`)

> **Rule:** Automated & static checks validate logic, SQLite persistence, Isolate parsing, queue behavior with fake clock/bridge, UI state, and Gradle builds. Real hardware/OS behaviors are marked **UNTESTED** until confirmed on physical Android devices.

### `docs/DECISIONS.md` Audit

| # | Decision | Status | Evidence / Notes |
| :---: | :--- | :--- | :--- |
| 1 | Swipe from recents stops sending; pending wait for Resume/Cancel | **PASS** (code & unit tests) / **UNTESTED** (device) | `SmsForegroundService.onTaskRemoved` releases WakeLock, stops foreground service, destroys cached `FlutterEngine`; `START_NOT_STICKY` prevents restart; `QueueEngine.recoverOnLaunch` marks in-flight `INTERRUPTED` and prompts Resume/Cancel. |
| 2 | Max 100 SMS send attempts per local calendar day (retries included) | **PASS** | Verified in `QueueEngine` + `queue_engine_test.dart` (`100/101` boundary, local midnight reset) and `CampaignReportController` retry cap check. |
| 3 | Contacts never hard-deleted; `deleted_at` set, history preserved | **PASS** | Verified in `ContactRepository`, `send_logs.contact_id ON DELETE RESTRICT`, `database_test.dart`, and `contacts_screen_test.dart`. |
| 4 | Sent and successful (`sent`/`delivered`) counts per contact & batch | **PASS** | Query-derived aggregates verified in `contact_repository.dart`, `import_batch_repository.dart`, `campaign_history_screen_test.dart`. |
| 5 | Numbers stored exclusively as `+2519XXXXXXXX` / `+2517XXXXXXXX`; no configurable country code | **PASS** | `PhoneNormalizer` & `phone_normalizer_test.dart` cover all valid/invalid patterns; no country code setting exists in DB or Settings UI. |
| 6 | Mid-send interruption = `failed` / `INTERRUPTED`; never resend automatically | **PASS** | Verified in `QueueEngine.recoverOnLaunch`, `queue_engine_test.dart`, and duplicate-send warning modal in `CampaignReportScreen`. |
| 7 | Settings backup export-only; Clear data requires typed confirmation (`CLEAR`) & disabled while sending | **PASS** | Verified in `SettingsRepository`, `SettingsScreen`, `SettingsController`, and `settings_screen_test.dart`. |
| 8 | State management is Riverpod (`flutter_riverpod`) | **PASS** | All feature controllers and services wired via `flutter_riverpod` providers. |

### `docs/SPEC.md` Audit

| Section | Requirement | Status | Evidence / Notes |
| :--- | :--- | :--- | :--- |
| 2.1–2.3 | Android-only (`minSdk 23`, `targetSdk 35`, `compileSdk 35`), Flutter `3.32.8`, pinned deps, offline | **PASS** | Verified in `android/app/build.gradle.kts`, `.fvmrc` / `fvm flutter --version`, and `pubspec.yaml` / `pubspec.lock`. |
| 3.1 | CSV/XLSX SAF import, 5-row preview, header toggle, column mapping, Isolate parsing, batch tx, duplicate Skip/Update, summary | **PASS** (automated) / **UNTESTED** (device SAF) | Covered by `csv_parser_test.dart`, `excel_parser_test.dart`, `contact_import_service_test.dart` (including 5,000-row and rollback tests), `import_wizard_screen_test.dart`. |
| 3.2 | Contact directory, search, tag/batch chips, add/edit/archive, select all filtered, sticky bar | **PASS** | Covered by `contact_repository` + `contacts_screen_test.dart`. |
| 3.3 | Multi-message composer, reorder, GSM-7 (160/153) & UCS-2 (70/67) counters, `{name}` expansion | **PASS** | Covered by `sms_segment_counter_test.dart`, `compose_campaign_controller_test.dart`, `compose_campaign_screen_test.dart`. |
| 3.4 | Dual-SIM detection & Single/Alternate/Single-SIM routing | **PASS** (mocked/Kotlin) / **UNTESTED** (real Dual-SIM hardware) | `SmsDispatcher.kt` + `sms_bridge_test.dart` + `queue_engine_test.dart` + `compose_campaign_screen_test.dart`. |
| 3.5–3.6 | Queue engine, delay + rate guard, foreground service, Pause/Resume/Cancel, tabs, error codes, manual retry | **PASS** (automated) / **UNTESTED** (real radio & carrier) | Covered by `queue_engine_test.dart`, `campaign_report_screen_test.dart`, `SmsPartAggregatorTest.kt`. |
| 3.7 | Campaign history & CSV export (UTF-8 BOM, formula neutralization, Amharic) | **PASS** | Covered by `campaign_csv_exporter_test.dart` and `campaign_history_screen_test.dart`. |
| 4.1–4.2 | SQLite schema, FK constraints, `send_attempts`, versioned migration v1 -> v2, crash recovery | **PASS** | Covered by `database_test.dart` and `launch_recovery_test.dart`. |
| 5.1–5.4 | Kotlin channels, API 23–35+ `SmsManager` / `PendingIntent` / `RECEIVER_NOT_EXPORTED`, 30s timeout, manifest permissions | **PASS** (Kotlin/mock) / **UNTESTED** (API 23 & 33+ runtime) | Audited Kotlin files & manifest; hardware execution requires physical devices. |
| 6–8 | Architecture, Isolate 5,000-row performance, WakeLock lifecycle, Android SMS confirmation tip, permission revocation recovery | **PASS** (automated) / **UNTESTED** (device battery/Doze) | Audited code, 5,000-row benchmark test, permission prompt & Settings tip card. |
| 9 | Device QA Checklist (Android 6.0 API 23, Android 13–15 API 33–35, Dual-SIM, Airplane Mode retry, Unicode/multipart, swipe-away, Excel real file) | **UNTESTED** | Must be verified on physical device(s) before tagging `v1.0.0`. |

---

## 4. Device Verification Checklist (Required Before Tagging `v1.0.0`)

Please install the matching release APK from CI (or local build) and confirm each item on physical hardware:

1. [ ] **Android 6.0 (API 23) Device:** Install APK (`armeabi-v7a` or `universal`), grant `SEND_SMS` + `READ_PHONE_STATE`, verify SIM listing, and send a multipart (>160 GSM-7 / >70 Amharic) SMS without crash.
2. [ ] **Android 13–15 (API 33–35) Device:** Grant notification + SMS + phone permissions, confirm foreground notification appears cleanly without `SecurityException`, and confirm sending continues while screen is locked.
3. [ ] **Excel & CSV Real Import:** Import a real `.xlsx` / `.csv` from Android file picker with numeric phone cells (`911223344.0`), blanks, duplicates, and Amharic names; verify counts & invalid row list.
4. [ ] **Dual-SIM Routing:** Send a small batch using SIM 1 only, SIM 2 only, and Alternate SIM mode; verify outgoing SMS arrive from the expected SIM slots.
5. [ ] **Swipe-Away & Process Death Recovery:** Start a campaign with >= 4 contacts (`3s` delay), swipe the app from Android Recents mid-send; confirm sending stops immediately, notification disappears, and relaunching marks the in-flight item `INTERRUPTED` (`failed`) and prompts **Resume** / **Cancel** without auto-resending.
6. [ ] **Failure & Retry (`RADIO_OFF`):** Enable Airplane Mode mid-campaign, confirm failed log shows `RADIO_OFF`, disable Airplane Mode, tap **Retry Failed** (optionally switch SIM), and verify delivery.
7. [ ] **History Export & Backup:** Export a campaign CSV report and a read-only SQLite database backup via Android save dialog; confirm Amharic renders cleanly in spreadsheet software and backup `.db` opens in SQLite.
