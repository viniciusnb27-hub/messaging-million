CREATE TABLE messages (
    id UUID PRIMARY KEY,
    campaign_id TEXT NOT NULL,
    recipient TEXT NOT NULL,
    template_json JSONB NOT NULL,
    consent_reference TEXT NOT NULL,
    expires_at TIMESTAMPTZ NOT NULL,
    status TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN
        ('PENDING', 'SUBMITTING', 'RETRY', 'ACCEPTED', 'SENT', 'DELIVERED', 'READ', 'FAILED', 'UNKNOWN', 'EXPIRED')),
    provider_id TEXT,
    attempt_count INTEGER NOT NULL DEFAULT 0 CHECK (attempt_count >= 0),
    lease_token UUID,
    lease_until TIMESTAMPTZ,
    next_attempt_at TIMESTAMPTZ,
    last_error_code TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    CONSTRAINT messages_campaign_recipient_unique UNIQUE (campaign_id, recipient),
    CONSTRAINT messages_provider_id_unique UNIQUE (provider_id),
    CONSTRAINT messages_submission_lease CHECK (
        (status = 'SUBMITTING' AND lease_token IS NOT NULL AND lease_until IS NOT NULL)
        OR (status <> 'SUBMITTING' AND lease_token IS NULL AND lease_until IS NULL)
    ),
    CONSTRAINT messages_nonempty_fields CHECK (
        length(btrim(campaign_id)) > 0 AND length(btrim(recipient)) > 0
        AND length(btrim(consent_reference)) > 0
    )
);

CREATE INDEX messages_due_idx ON messages (next_attempt_at, id)
    WHERE status IN ('PENDING', 'RETRY');
CREATE INDEX messages_expiration_idx ON messages (expires_at, id)
    WHERE status IN ('PENDING', 'RETRY');
CREATE INDEX messages_submission_lease_idx ON messages (lease_until, id)
    WHERE status = 'SUBMITTING';
CREATE INDEX messages_campaign_status_idx ON messages (campaign_id, status);

CREATE TABLE message_outbox (
    id UUID PRIMARY KEY,
    message_id UUID NOT NULL REFERENCES messages (id),
    attempt_number INTEGER NOT NULL CHECK (attempt_number > 0),
    status TEXT NOT NULL DEFAULT 'PENDING' CHECK (status IN ('PENDING', 'IN_FLIGHT', 'PUBLISHED', 'CANCELLED')),
    available_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    lease_token UUID,
    lease_until TIMESTAMPTZ,
    created_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    published_at TIMESTAMPTZ,
    CONSTRAINT message_outbox_attempt_unique UNIQUE (message_id, attempt_number),
    CONSTRAINT message_outbox_lease CHECK (
        (status = 'IN_FLIGHT' AND lease_token IS NOT NULL AND lease_until IS NOT NULL)
        OR (status <> 'IN_FLIGHT' AND lease_token IS NULL AND lease_until IS NULL)
    )
);

CREATE INDEX message_outbox_pending_idx ON message_outbox (available_at, created_at, id)
    WHERE status = 'PENDING';
CREATE INDEX message_outbox_lease_idx ON message_outbox (lease_until, id)
    WHERE status = 'IN_FLIGHT';

CREATE TABLE message_webhook_events (
    event_key TEXT PRIMARY KEY,
    message_id UUID NOT NULL REFERENCES messages (id),
    provider_id TEXT NOT NULL,
    status TEXT NOT NULL,
    error_code TEXT,
    occurred_at TIMESTAMPTZ,
    received_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX message_webhook_events_message_idx ON message_webhook_events (message_id, received_at);

-- A provider callback can precede the HTTP acceptance response and omit the
-- internal callback UUID. Keep that evidence until its provider ID is bound.
CREATE TABLE message_webhook_inbox (
    event_key TEXT PRIMARY KEY,
    provider_id TEXT NOT NULL,
    status TEXT NOT NULL,
    error_code TEXT,
    occurred_at TIMESTAMPTZ,
    received_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX message_webhook_inbox_provider_idx ON message_webhook_inbox (provider_id, received_at);

CREATE TABLE message_rate_limits (
    scope TEXT PRIMARY KEY,
    next_slot_at TIMESTAMPTZ NOT NULL
);
