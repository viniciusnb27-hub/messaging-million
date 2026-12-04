-- Somente leitura. Usar psql -v campaign=ID e enviar este arquivo via stdin.
SET default_transaction_read_only = on;
SET statement_timeout = '30s';
SET timezone = 'UTC';
SELECT clock_timestamp() AS database_utc;
SELECT m.status, m.attempt_count, (m.provider_id IS NULL) AS no_provider,
       o.status AS next_outbox_status, count(*) AS messages,
       min(m.expires_at) AS earliest_expiry, max(m.expires_at) AS latest_expiry,
       count(*) FILTER (WHERE m.expires_at <= statement_timestamp()) AS past_expiry
FROM messages m LEFT JOIN message_outbox o
  ON o.message_id = m.id AND o.attempt_number = m.attempt_count + 1
WHERE m.campaign_id = :'campaign' AND m.status IN ('PENDING','RETRY','EXPIRED')
GROUP BY m.status, m.attempt_count, (m.provider_id IS NULL), o.status
ORDER BY m.status, m.attempt_count, o.status;
