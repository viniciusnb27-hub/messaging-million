-- Several Meta Business Managers (BMs), each with its own System User token, and the
-- WhatsApp phone numbers (senders) that belong to them.
--
-- Tokens are NOT stored here: they come from META_BM_TOKENS in the process environment,
-- keyed by bm_key. This table holds only identifiers, limits and the on/off switch.
--
-- daily_limit follows Meta's business-initiated messaging limit, which counts unique
-- recipients in a rolling 24 hours per business portfolio. Start low (for example 4000)
-- and raise it as Meta raises the portfolio's tier.

CREATE TABLE meta_business_accounts (
    bm_key TEXT PRIMARY KEY CHECK (bm_key ~ '^[a-z0-9][a-z0-9_-]{0,63}$'),
    display_name TEXT CHECK (display_name IS NULL OR length(display_name) <= 120),
    daily_limit INTEGER NOT NULL CHECK (daily_limit BETWEEN 1 AND 10000000),
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);

CREATE TABLE meta_senders (
    phone_number_id TEXT PRIMARY KEY CHECK (phone_number_id ~ '^[0-9]{5,32}$'),
    bm_key TEXT NOT NULL REFERENCES meta_business_accounts (bm_key),
    waba_id TEXT NOT NULL CHECK (waba_id ~ '^[0-9]{5,32}$'),
    display_phone_number TEXT CHECK (display_phone_number IS NULL OR length(display_phone_number) <= 32),
    messages_per_second INTEGER NOT NULL DEFAULT 10 CHECK (messages_per_second BETWEEN 1 AND 1000),
    message_path TEXT NOT NULL DEFAULT '/messages'
        CHECK (message_path IN ('/messages', '/marketing_messages')),
    enabled BOOLEAN NOT NULL DEFAULT TRUE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX meta_senders_bm_idx ON meta_senders (bm_key);

-- NULL keeps the original single-sender behaviour (META_PHONE_NUMBER_ID).
ALTER TABLE messages ADD COLUMN sender_id TEXT REFERENCES meta_senders (phone_number_id);
CREATE INDEX messages_sender_status_idx ON messages (sender_id, status) WHERE sender_id IS NOT NULL;

-- One row per BM and recipient: the last time a business-initiated message to that
-- recipient was submitted through the BM. A recipient counts against the daily limit
-- while last_submitted_at is inside the rolling 24 hours.
CREATE TABLE meta_bm_recipient_usage (
    bm_key TEXT NOT NULL REFERENCES meta_business_accounts (bm_key),
    recipient TEXT NOT NULL,
    last_submitted_at TIMESTAMPTZ NOT NULL,
    PRIMARY KEY (bm_key, recipient)
);
CREATE INDEX meta_bm_recipient_usage_window_idx ON meta_bm_recipient_usage (bm_key, last_submitted_at);
