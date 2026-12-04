-- This is an internal pilot ceiling, not a provider/account quota. Never reset
-- used_requests on application startup or refund an uncertain submission.
CREATE TABLE meta_pilot_budgets (
    campaign_id TEXT PRIMARY KEY CHECK (
        length(btrim(campaign_id)) > 0 AND length(campaign_id) <= 120
    ),
    max_requests INTEGER NOT NULL CHECK (max_requests BETWEEN 1 AND 100),
    used_requests INTEGER NOT NULL DEFAULT 0 CHECK (
        used_requests >= 0 AND used_requests <= max_requests
    ),
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
