// Shared application quota and capacity constants.

/// Maximum SMS send attempts allowed per local calendar day (`DECISIONS.md #2`).
///
/// Counts every dispatched attempt (including manual retries). Any campaign
/// already paused at an earlier cap remains paused until resumed manually.
const int kDailySmsLimit = 500;
