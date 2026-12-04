-- Internal RCS pilot ceiling. Each outbound attempt consumes a committed permit.
CREATE TABLE rcs_pilot_budgets (
    campaign_id TEXT PRIMARY KEY CHECK (length(btrim(campaign_id)) > 0 AND length(campaign_id) <= 120),
    max_requests INTEGER NOT NULL CHECK (max_requests BETWEEN 1 AND 100),
    used_requests INTEGER NOT NULL DEFAULT 0 CHECK (used_requests >= 0 AND used_requests <= max_requests),
    scope_fingerprint CHAR(64) NOT NULL CHECK (scope_fingerprint ~ '^[a-f0-9]{64}$'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

-- First receipt time provides a stable event identity when Twilio omits event time.
CREATE TABLE rcs_callback_receipts (
    event_key CHAR(64) PRIMARY KEY,
    received_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
