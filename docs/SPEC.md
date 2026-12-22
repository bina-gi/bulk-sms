# Dual-SIM Bulk SMS Application — System Specification

## 1. Executive Summary
This document defines the complete functional, architectural, database, and native Android specifications for an offline-first **Bulk SMS Android Application** built with **Flutter** and **SQLite**. The application enables users to import contacts from Excel (`.xlsx`) and CSV (`.csv`) files into a local database, select specific recipients, compose one or more sequential SMS messages, choose which SIM card(s) to send from, and track **Successful** vs. **Unsuccessful** deliveries with one-tap retry support.

---

## 2. Platform Constraints & Toolchain Requirements

### 2.1 Target Platform & Distribution
* **Target OS:** Android **6.0 (API 23)** and above (`minSdk = 23`, `targetSdk = 35`, `compileSdk = 35`).
* **iOS:** Not supported. iOS does not permit automated background SMS sending.
* **Distribution:** Intended for direct APK sideloading (personal/internal use). Google Play restricts `SEND_SMS` to default SMS handlers.
* **Backend:** None. 100% offline, local-first architecture using SQLite.

### 2.2 Flutter Toolchain Lock (Critical for Android 6.0)
Because Flutter 3.35+ raised the minimum Android SDK to API 24 (Android 7.0), the project **must** pin the Flutter SDK to **3.32.x** (e.g., `3.32.8`) using a version manager such as FVM (`fvm use 3.32.8`).

### 2.3 Core Dependencies (`pubspec.yaml`)
All packages must be pinned to versions supporting `minSdkVersion <= 23`:
* `sqflite` & `path`: Local SQLite database persistence.
* `file_picker`: Native Storage Access Framework (SAF) file picker for `.csv` and `.xlsx` files.
* `csv`: RFC 4180 CSV parser.
* `excel`: Pure-Dart `.xlsx` spreadsheet parser.
* `permission_handler`: Runtime permission requests (API 23+ and API 33+).
* `provider` or `flutter_riverpod`: Lightweight reactive state management.

---

## 3. Functional Specifications

### 3.1 Contact Import (Excel & CSV)
Contacts are **not** synced from the device phonebook. All contacts are imported from files or added manually and stored locally in SQLite.

1. **File Selection:**
   * Supported formats: `.csv`, `.xlsx`.
   * Uses Android's `ACTION_OPEN_DOCUMENT` (via `file_picker`) so no broad `READ_EXTERNAL_STORAGE` permission is required.
2. **Column Mapping Preview:**
   * Parse the first 5 rows and display a preview table.
   * Toggle: **"First row is header"** (default: `true`).
   * User maps columns:
     * **Phone Number** *(Required)*
     * **Name** *(Optional — defaults to empty string or phone number)*
     * **Group / Tag** *(Optional — defaults to the imported filename, e.g., `clients_dec.xlsx`)*
3. **Parsing & Data Cleaning (Background Dart `Isolate`):**
   * Run parsing off the main UI thread to prevent ANRs (Application Not Responding) on older Android 6.0 devices.
   * **Normalization Rules:**
     * Trim whitespace and remove formatting characters (`-`, `(`, `)`, spaces).
     * Strip Excel float artifacts (e.g., `911223344.0` $\rightarrow$ `911223344`).
     * Optional user-configurable **Default Country Code / Leading Zero Rule** (e.g., prepend `0` or `+251` if missing).
     * Reject rows with fewer than 7 digits or invalid non-numeric characters (except leading `+`).
   * **Duplicate Handling:**
     * Deduplicate against existing `contacts.phone_number` in SQLite.
     * User selects behavior before confirming import: **Skip Duplicates** (default) or **Update Existing Name & Tag**.
4. **Import Summary:**
   * Display modal summary: `Total Rows`, `Imported`, `Duplicates Skipped/Updated`, and `Invalid Rows` (with downloadable/viewable list of invalid row numbers).

### 3.2 Local Contact Management & Selection-Based Sending
* **Contact Directory:** Persistent list of all imported and manually created contacts.
* **Search & Filter:**
  * Real-time search by `name` or `phone_number`.
  * Filter chips by `group_tag` or `import_batch_id` (imported file).
* **CRUD Operations:** Manually add a single contact, edit contact details, delete individual contacts, or **Delete Entire Import Batch** (removes all contacts from a specific file).
* **Multi-Selection Engine:**
  * Checkbox per contact.
  * **Select All (Filtered)** / **Deselect All**.
  * Sticky bottom action bar showing selected count (e.g., `42 Selected — Compose Message`).

### 3.3 Multi-Message Composer
* **1 or More Messages:**
  * Users can attach **1 to $N$** distinct message cards to a single campaign.
  * Reorderable list (drag-and-drop or up/down arrows) defining `sequence_order`.
  * Messages are sent sequentially per recipient (e.g., Contact A receives Msg 1, then Msg 2; or Msg 1 to all, then Msg 2 to all — default: **per-contact sequential**).
* **Character & SMS Segment Counter:**
  * Automatically detect encoding:
    * **GSM-7:** 160 chars (single SMS), 153 chars/segment (multipart).
    * **UCS-2 / Unicode** (e.g., Amharic, Arabic, emojis): 70 chars (single SMS), 67 chars/segment (multipart).
  * Display live counter: `Chars: 142 | Encoding: GSM-7 | Segments: 1`.
* **Personalization Placeholders (Optional):**
  * Support `{name}` token, dynamically replaced with `contact.name` at dispatch time (falls back to empty string if blank).

### 3.4 SIM Card Selection & Routing
* **Active SIM Detection:** Query Android's `SubscriptionManager` before launching a campaign to list all active SIMs with their `slotIndex` (`SIM 1`, `SIM 2`), `carrierName`, and `displayName`.
* **Selection Modes:**
  1. **Single SIM (`SIM 1` or `SIM 2`):** All messages in the campaign route through the selected `subscriptionId`.
  2. **Alternate / Split Mode:** Distributes recipients evenly across SIM 1 and SIM 2 (even-indexed recipients on SIM 1, odd-indexed on SIM 2) to mitigate per-SIM carrier rate limits.
  3. **Single-SIM Device Handling:** Automatically locks to the single available SIM and hides the dual-SIM toggle.

### 3.5 Sending Queue, Throttling & Foreground Execution
* **Sequential Queue:** Processes `send_logs` where `status = 'pending'` one at a time.
* **Configurable Delay:** Default `3000 ms` (3 seconds) between dispatches; configurable between `1s` and `30s` to avoid carrier spam filters and Android's internal SMS rate limiter.
* **Foreground Service:** Runs an Android Foreground Service with a persistent progress notification (`Sending SMS: 14 / 50 — Failed: 1`) so the OS does not kill the queue when the screen locks or the user switches apps.
* **Playback Controls:**
  * **Pause:** Halts dispatch after the current in-flight message; sets campaign `status = 'paused'`.
  * **Resume:** Resumes remaining `pending` rows.
  * **Cancel:** Marks remaining `pending` rows as `cancelled` and stops the foreground service.

### 3.6 Delivery Tracking (Successful vs. Unsuccessful) & Retry
Every `(contact × message)` pair is tracked individually in `send_logs`:
* **Pending:** Queued, not yet dispatched.
* **Sending:** Handed to Android `SmsManager`, awaiting `sentIntent` broadcast.
* **Successful (`sent` / `delivered`):**
  * `sent`: Confirmed accepted by carrier via `Activity.RESULT_OK`.
  * `delivered`: Optional carrier delivery receipt via `deliveryIntent` (where supported by the carrier).
* **Unsuccessful (`failed`):**
  * Captures exact Android error code (`GENERIC_FAILURE`, `NO_SERVICE`, `NULL_PDU`, `RADIO_OFF`, `TIMEOUT`).
* **One-Tap Retry:**
  * On the **Unsuccessful** tab, provide a **Retry All Failed** button (or retry individually selected failed items).
  * Allow the user to **switch SIM cards** before retrying (e.g., if SIM 1 ran out of credit or signal).

### 3.7 Campaign History & Reporting
* List all past campaigns with timestamp, title, SIM used, total messages, Successful count, and Unsuccessful count.
* Ability to export a campaign's **Unsuccessful** or **Full** report back to `.csv` for record-keeping.

---

## 4. Local SQLite Database Specification

### 4.1 Complete Schema (DDL)
```sql
PRAGMA foreign_keys = ON;

CREATE TABLE import_batches (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  file_name TEXT NOT NULL,
  file_type TEXT NOT NULL,              -- 'csv' | 'xlsx'
  imported_count INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL           -- Unix epoch ms
);

CREATE TABLE contacts (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  import_batch_id INTEGER,              -- NULL if added manually
  name TEXT NOT NULL DEFAULT '',
  phone_number TEXT NOT NULL UNIQUE,    -- Normalized phone number
  group_tag TEXT NOT NULL DEFAULT '',
  created_at INTEGER NOT NULL,
  FOREIGN KEY (import_batch_id) REFERENCES import_batches(id) ON DELETE SET NULL
);

CREATE TABLE campaigns (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  title TEXT NOT NULL,
  sim_mode TEXT NOT NULL,               -- 'single' | 'alternate'
  sim_subscription_id INTEGER,          -- Used when sim_mode = 'single'
  sim_label TEXT NOT NULL DEFAULT '',   -- Snapshot e.g., 'SIM 1 (Ethio Telecom)'
  delay_ms INTEGER NOT NULL DEFAULT 3000,
  status TEXT NOT NULL DEFAULT 'draft', -- 'draft' | 'running' | 'paused' | 'completed' | 'cancelled'
  created_at INTEGER NOT NULL
);

CREATE TABLE campaign_messages (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  campaign_id INTEGER NOT NULL,
  sequence_order INTEGER NOT NULL,      -- 1, 2, 3...
  body TEXT NOT NULL,
  FOREIGN KEY (campaign_id) REFERENCES campaigns(id) ON DELETE CASCADE
);

CREATE TABLE send_logs (
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  campaign_id INTEGER NOT NULL,
  contact_id INTEGER NOT NULL,
  message_id INTEGER NOT NULL,
  phone_snapshot TEXT NOT NULL,         -- Preserved even if contact is later edited/deleted
  name_snapshot TEXT NOT NULL DEFAULT '',
  sim_subscription_id INTEGER,
  sim_slot_index INTEGER,
  status TEXT NOT NULL DEFAULT 'pending', -- 'pending' | 'sending' | 'sent' | 'delivered' | 'failed' | 'cancelled'
  error_code TEXT,                      -- 'GENERIC_FAILURE' | 'NO_SERVICE' | 'RADIO_OFF' | 'TIMEOUT'
  sent_at INTEGER,
  FOREIGN KEY (campaign_id) REFERENCES campaigns(id) ON DELETE CASCADE,
  FOREIGN KEY (contact_id) REFERENCES contacts(id) ON DELETE CASCADE,
  FOREIGN KEY (message_id) REFERENCES campaign_messages(id) ON DELETE CASCADE
);

CREATE INDEX idx_contacts_group ON contacts(group_tag);
CREATE INDEX idx_contacts_batch ON contacts(import_batch_id);
CREATE INDEX idx_logs_campaign_status ON send_logs(campaign_id, status);
```

### 4.2 Crash & Process-Death Recovery
If the app is force-closed while a campaign is `running`:
* On next app launch, query `campaigns WHERE status = 'running'`.
* Reset any `send_logs` stuck in `status = 'sending'` back to `'pending'` (or mark as `'failed'` with `error_code = 'INTERRUPTED'`).
* Prompt the user to **Resume Campaign** or **Cancel**.

---

## 5. Native Android Bridge Specification (Kotlin)

To guarantee stability across Android 6.0 (API 23) through Android 15 (API 35+), SMS dispatch and Dual-SIM detection must be implemented natively in Kotlin rather than relying on unmaintained third-party SMS plugins.

### 5.1 Platform Channels
* **`MethodChannel("com.bulksms.app/sms_methods")`**
  * `getAvailableSims()` $\rightarrow$ `List<Map<String, Any>>`
    * Returns: `[{ "subscriptionId": Int, "slotIndex": Int, "carrierName": String, "displayName": String }]`
  * `sendSms(args: Map)`
    * Inputs: `logId: Int`, `phoneNumber: String`, `message: String`, `subscriptionId: Int`
    * Uses `divideMessage(message)` + `sendMultipartTextMessage(...)` so both short and long messages are handled uniformly.
  * `startForegroundService(args: Map)` / `updateNotification(args: Map)` / `stopForegroundService()`
* **`EventChannel("com.bulksms.app/sms_events")`**
  * Streams JSON-compatible maps to Flutter whenever a `BroadcastReceiver` fires:
    * `{ "logId": Int, "status": "sent" | "delivered" | "failed", "errorCode": String? }`

### 5.2 API-Level Compatibility Matrix (API 23 – API 35+)

| Capability | Android 6.0 – 7.1 (API 23–25) | Android 8.0 – 11 (API 26–30) | Android 12+ (API 31+) |
| :--- | :--- | :--- | :--- |
| **`SmsManager` Instance** | `SmsManager.getSmsManagerForSubscriptionId(subId)` | `SmsManager.getSmsManagerForSubscriptionId(subId)` | `context.getSystemService(SmsManager::class.java).createForSubscriptionId(subId)` |
| **Foreground Service** | `startService(intent)` + `startForeground(id, notif)` | `startForegroundService(intent)` + `NotificationChannel` | Same + `android:foregroundServiceType="dataSync"` (API 34+) |
| **`PendingIntent` Flags** | `PendingIntent.FLAG_UPDATE_CURRENT` | `PendingIntent.FLAG_UPDATE_CURRENT` | `FLAG_UPDATE_CURRENT or FLAG_MUTABLE` |
| **`BroadcastReceiver`** | `registerReceiver(receiver, filter)` | `registerReceiver(receiver, filter)` | Add `Context.RECEIVER_NOT_EXPORTED` on API 33+ |
| **Notifications Permission** | Granted automatically | Granted automatically | Must request `POST_NOTIFICATIONS` at runtime (API 33+) |

### 5.3 Timeout Guard
If Android never fires the `sentIntent` broadcast (e.g., modem hang on older Android 6.0 devices), a Dart-side timer (default `30 seconds`) marks the `send_log` as `failed` with `error_code = 'TIMEOUT'` and advances the queue so the campaign never freezes.

### 5.4 Required `AndroidManifest.xml` Permissions
```xml
<uses-permission android:name="android.permission.SEND_SMS" />
<uses-permission android:name="android.permission.READ_PHONE_STATE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE" />
<uses-permission android:name="android.permission.FOREGROUND_SERVICE_DATA_SYNC" />
<uses-permission android:name="android.permission.POST_NOTIFICATIONS" />
<uses-permission android:name="android.permission.WAKE_LOCK" />
```

---

## 6. Application Architecture & Folder Structure

```text
lib/
├── main.dart
├── core/
│   ├── database/
│   │   └── app_database.dart         # SQLite singleton, DDL, migrations
│   ├── native/
│   │   └── sms_bridge.dart           # MethodChannel & EventChannel wrapper
│   └── utils/
│       ├── phone_normalizer.dart     # Cleaning & validation rules
│       └── sms_segment_counter.dart  # GSM-7 vs UCS-2 segment calculator
├── features/
│   ├── contacts/
│   │   ├── models/                   # Contact, ImportBatch
│   │   ├── services/                 # CsvParser, ExcelParser (Isolate)
│   │   └── screens/                  # ContactsScreen, ImportWizardScreen
│   ├── composer/
│   │   └── screens/                  # ComposeCampaignScreen (messages + SIM picker)
│   └── campaigns/
│       ├── models/                   # Campaign, CampaignMessage, SendLog
│       ├── services/                 # QueueEngine (sequential dispatch + retry)
│       └── screens/                  # CampaignReportScreen, HistoryScreen
android/app/src/main/kotlin/.../
├── MainActivity.kt                   # Channel registration
├── SmsDispatcher.kt                  # API 23–35+ SmsManager & SubscriptionManager
├── SmsForegroundService.kt           # Persistent notification & WakeLock
└── SmsBroadcastReceivers.kt          # Sent & Delivered PendingIntent handlers
```

---

## 7. UI / UX Screen-by-Screen Specification

1. **Bottom Navigation Bar (3 Primary Tabs):**
   * **Contacts** | **Campaigns (History)** | **Settings**
2. **Contacts Screen:**
   * Top AppBar: Search icon, **Import (CSV/Excel)** button, **+ Add Manual** button.
   * Horizontal filter bar: `All`, plus chips for each `group_tag` / imported file.
   * Selectable list with checkboxes, name, phone number, and tag badge.
   * Floating/Sticky bottom bar when $\ge 1$ contact is selected: `Selected: N` + **Compose** button.
3. **Import Wizard Screen:**
   * Step 1: Pick `.csv` or `.xlsx` file.
   * Step 2: Preview 5 rows, toggle header row, map `Phone`, `Name`, `Tag`, choose duplicate rule.
   * Step 3: Progress spinner (Isolate) $\rightarrow$ Import Summary card.
4. **Compose & SIM Configuration Screen:**
   * Recipient summary chip (`Sending to N contacts`).
   * Campaign Title input (auto-filled with date/time, editable).
   * **Message Cards List:** Add/remove/reorder 1+ message text fields, each with live character/segment counter and `{name}` insert chip.
   * **SIM Selector:** Radio cards for `SIM 1 (Carrier)`, `SIM 2 (Carrier)`, or `Alternate SIMs`.
   * **Delay Slider:** `1s` to `30s` (default `3s`).
   * Primary CTA: **Start Sending**.
5. **Campaign Progress & Report Screen:**
   * Top Progress Card: Progress bar, `Sent / Failed / Pending` counters, active SIM badge, **Pause / Resume / Cancel** buttons.
   * Three Tabs:
     * **Successful:** List of `sent` and `delivered` logs with timestamps and SIM used.
     * **Unsuccessful:** List of `failed` logs with human-readable error reason + **Retry Failed** button (opens modal to optionally switch SIM before retrying).
     * **Pending:** Remaining queued items.
6. **Settings Screen:**
   * Default send delay, default country code/leading-zero normalization rule, permission status checker, and database backup/clear options.

---

## 8. Non-Functional Requirements & Edge Cases

* **Performance:** Importing 5,000+ rows from `.xlsx`/`.csv` must run in a Dart `Isolate` and insert via a single SQLite `batch.commit(noResult: true)` transaction so it completes in seconds without UI jank on Android 6.0 hardware.
* **Battery & Doze Mode:** Acquire a partial `WakeLock` inside `SmsForegroundService` during active campaigns and release it immediately upon pause, completion, or cancellation.
* **Android Internal SMS Rate Limit:** Stock Android enforces an OS-level confirmation dialog after ~30 SMS within 30 minutes per app. The configurable delay (3s+) and Alternate SIM mode help mitigate carrier throttling, and users should be informed via an in-app tip if sending very large batches.
* **Permission Revocation:** Before starting or resuming any campaign, verify `SEND_SMS` and `READ_PHONE_STATE` are granted; if denied, display an explanation dialog with a direct link to App Settings.

---

## 9. Testing & QA Checklist

* [ ] **Android 6.0 (API 23) Device/Emulator:** Verify app installs, requests runtime permissions, lists both SIMs, and sends multipart SMS without crashes.
* [ ] **Android 13–15 (API 33–35) Device:** Verify `POST_NOTIFICATIONS`, `FLAG_MUTABLE`, `RECEIVER_NOT_EXPORTED`, and `foregroundServiceType` work without `SecurityException`.
* [ ] **Excel Edge Cases:** Test `.xlsx` with numeric phone columns (`911223344.0`), blank rows, missing names, and duplicate numbers.
* [ ] **Dual-SIM Routing:** Confirm SIM 1-only, SIM 2-only, and Alternate SIM modes dispatch via the intended SIM slots.
* [ ] **Failure & Retry:** Toggle Airplane Mode mid-campaign $\rightarrow$ verify logs move to **Unsuccessful (`RADIO_OFF`)** $\rightarrow$ disable Airplane Mode $\rightarrow$ tap **Retry Failed** and confirm delivery.
* [ ] **Multi-Message & Unicode:** Send a 2-message batch containing a >160-char GSM-7 message and a >70-char Unicode message; verify both arrive intact.