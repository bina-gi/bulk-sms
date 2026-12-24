# Architectural & Product Decisions

These decisions are binding and **override `docs/SPEC.md`** wherever there is a conflict.

1. **App Swipe / Task Removal:** Swiping the app from recents stops sending; pending rows remain pending and wait for explicit **Resume** or **Cancel** on next launch.
2. **Daily Send Cap:** Maximum **500 SMS send attempts per local calendar day**, including retries.
3. **Contact Soft Deletion:** Contacts are never hard-deleted; set `deleted_at` instead. Send and campaign history is always kept.
4. **Delivery & Sent Counts:** Show both **sent** (attempted/dispatched) and **successful** counts per contact and per import batch. **Successful** means status is `sent` or `delivered`.
5. **Phone Number Format & Validation:** Numbers are stored exclusively as `+251` followed by 9 digits starting with `9` or `7` (e.g., `+2519XXXXXXXX` or `+2517XXXXXXXX`). Anything else is invalid. There is **no** configurable country code.
6. **Mid-Send Interruption:** Any mid-send interruption sets the affected row to `status = 'failed'` with `error_code = 'INTERRUPTED'`. Never resend interrupted messages automatically.
7. **Settings Backup & Data Clear:** Settings backup is **export only** (no import/restore). **Clear data** requires typed confirmation before executing.
8. **State Management:** State management is **Riverpod** (`flutter_riverpod`).
