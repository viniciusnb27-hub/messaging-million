package com.example.messaging.store;

import com.example.messaging.gateway.WebhookEvent;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.DeserializationFeature;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Comparator;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.UUID;
import java.util.function.Supplier;

/**
 * Durable message state and transactional outbox. Database transactions coordinate
 * claims; no transaction or local lease can make an external send exactly-once.
 * An expired SUBMITTING claim is therefore quarantined as UNKNOWN.
 */
public final class MessageStore {
    private static final List<String> STATUSES = List.of("PENDING", "SUBMITTING", "RETRY",
            "ACCEPTED", "SENT", "DELIVERED", "READ", "FAILED", "UNKNOWN", "EXPIRED");

    private static final RowMapper<StoredMessage> MESSAGE_MAPPER = (rs, row) -> new StoredMessage(
            rs.getObject("id", UUID.class), rs.getString("campaign_id"), rs.getString("recipient"),
            rs.getString("template_json"), rs.getString("status"), rs.getString("provider_id"),
            rs.getInt("attempt_count"), rs.getTimestamp("expires_at").toInstant(),
            rs.getObject("lease_token", UUID.class), rs.getString("sender_id"));

    private final JdbcTemplate jdbc;
    private final ObjectMapper mapper;
    private final TransactionTemplate transactions;

    public MessageStore(JdbcTemplate jdbc, ObjectMapper mapper) {
        this.jdbc = Objects.requireNonNull(jdbc, "jdbc");
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        this.transactions = new TransactionTemplate(new DataSourceTransactionManager(
                Objects.requireNonNull(jdbc.getDataSource(), "jdbc dataSource")));
    }

    /** One transaction for the complete batch, including duplicate validation. */
    public List<UUID> enqueue(List<NewMessage> messages) {
        Objects.requireNonNull(messages, "messages");
        if (messages.isEmpty()) {
            return List.of();
        }
        List<PreparedMessage> prepared = new ArrayList<>(messages.size());
        for (int index = 0; index < messages.size(); index++) {
            NewMessage message = Objects.requireNonNull(messages.get(index), "message");
            requireText(message.campaignId(), "campaignId");
            requireText(message.recipient(), "recipient");
            requireText(message.consentReference(), "consentReference");
            Objects.requireNonNull(message.expiresAt(), "expiresAt");
            prepared.add(new PreparedMessage(index, message, normalizeTemplate(message.templateJson())));
        }
        // Deterministic key order prevents opposite-order batches from deadlocking
        // while PostgreSQL resolves concurrent inserts of the same logical keys.
        prepared.sort(Comparator.comparing((PreparedMessage p) -> p.message().campaignId())
                .thenComparing(p -> p.message().recipient()).thenComparingInt(PreparedMessage::index));
        return inTransaction(() -> {
            UUID[] result = new UUID[messages.size()];
            for (PreparedMessage item : prepared) {
                NewMessage message = item.message();
                UUID proposedId = UUID.randomUUID();
                List<UUID> inserted = jdbc.query("""
                        INSERT INTO messages (id, campaign_id, recipient, template_json,
                                              consent_reference, expires_at, next_attempt_at, sender_id)
                        VALUES (?, ?, ?, ?::jsonb, ?, ?, clock_timestamp(), ?)
                        ON CONFLICT (campaign_id, recipient) DO NOTHING
                        RETURNING id
                        """, (rs, row) -> rs.getObject("id", UUID.class), proposedId,
                        message.campaignId(), message.recipient(), item.templateJson(),
                        message.consentReference(), timestamp(message.expiresAt()), message.senderId());
                UUID messageId;
                if (!inserted.isEmpty()) {
                    messageId = inserted.getFirst();
                    jdbc.update("""
                            INSERT INTO message_outbox (id, message_id, attempt_number)
                            VALUES (?, ?, 1)
                            """, UUID.randomUUID(), messageId);
                } else {
                    messageId = jdbc.queryForObject("""
                            SELECT id, template_json = ?::jsonb AS same_template,
                                   consent_reference = ? AS same_consent,
                                   expires_at = ? AS same_expiration,
                                   sender_id IS NOT DISTINCT FROM ? AS same_sender
                            FROM messages WHERE campaign_id = ? AND recipient = ?
                            FOR UPDATE
                            """, (rs, row) -> {
                        if (!rs.getBoolean("same_template") || !rs.getBoolean("same_consent")
                                || !rs.getBoolean("same_expiration") || !rs.getBoolean("same_sender")) {
                            throw new IdempotencyConflictException();
                        }
                        return rs.getObject("id", UUID.class);
                    }, item.templateJson(), message.consentReference(), timestamp(message.expiresAt()),
                            message.senderId(), message.campaignId(), message.recipient());
                }
                result[item.index()] = messageId;
            }
            return List.copyOf(Arrays.asList(result));
        });
    }

    /** Expired publisher claims may be retried: queue consumers deduplicate by message ID. */
    public List<OutboxEntry> claimOutbox(int limit, Duration lease) {
        if (limit <= 0) {
            throw new IllegalArgumentException("limit must be positive");
        }
        double leaseSeconds = positiveSeconds(lease, "lease");
        return inTransaction(() -> {
            // Keep the two indexed schedules separate. Combining them with OR
            // forced a scan/join/sort of the entire million-row backlog before
            // LIMIT could be applied. Expired publisher leases get first access.
            List<OutboxEntry> candidates = new ArrayList<>(selectOutboxCandidates(limit, true));
            if (candidates.size() < limit) {
                candidates.addAll(selectOutboxCandidates(limit - candidates.size(), false));
            }
            for (OutboxEntry entry : candidates) {
                jdbc.update("""
                        UPDATE message_outbox
                        SET status = 'IN_FLIGHT', lease_token = ?,
                            lease_until = clock_timestamp() + (? * interval '1 second')
                        WHERE id = ?
                        """, entry.leaseToken(), leaseSeconds, entry.id());
            }
            return List.copyOf(candidates);
        });
    }

    private List<OutboxEntry> selectOutboxCandidates(int limit, boolean expiredLease) {
        String schedule = expiredLease
                ? "o.status = 'IN_FLIGHT' AND o.lease_until <= statement_timestamp()"
                : "o.status = 'PENDING' AND o.available_at <= statement_timestamp()";
        String ordering = expiredLease ? "o.lease_until, o.id" : "o.available_at, o.created_at, o.id";
        // statement_timestamp is stable within this query, allowing PostgreSQL
        // to use its time value as an index range. clock_timestamp stays in the
        // lease assignments and rate limiter, where the live clock is required.
        // Keep eligibility as a correlated primary-key lookup. An ordinary join
        // can become a global hash join and sort when a large campaign is partly
        // delivered, even after the two outbox schedules have been separated.
        // Filtering still happens BEFORE LIMIT, so stale/ineligible outboxes do
        // not consume the batch or hide eligible entries later in the index.
        return jdbc.query("""
                SELECT o.id, o.message_id
                FROM message_outbox o
                WHERE %s
                  AND (SELECT m.status IN ('PENDING', 'RETRY')
                              AND m.expires_at > statement_timestamp()
                              AND m.next_attempt_at <= statement_timestamp()
                              AND o.attempt_number = m.attempt_count + 1
                       FROM messages m WHERE m.id = o.message_id)
                ORDER BY %s
                LIMIT ? FOR UPDATE OF o SKIP LOCKED
                """.formatted(schedule, ordering), (rs, row) -> new OutboxEntry(
                rs.getObject("id", UUID.class), rs.getObject("message_id", UUID.class), UUID.randomUUID()), limit);
    }

    public void markPublished(OutboxEntry entry) {
        Objects.requireNonNull(entry, "entry");
        jdbc.update("""
                UPDATE message_outbox
                SET status = 'PUBLISHED', published_at = clock_timestamp(),
                    lease_token = NULL, lease_until = NULL
                WHERE id = ? AND message_id = ? AND status = 'IN_FLIGHT' AND lease_token = ?
                """, entry.id(), entry.messageId(), entry.leaseToken());
    }

    public void releaseOutbox(OutboxEntry entry, Duration delay) {
        Objects.requireNonNull(entry, "entry");
        double seconds = nonnegativeSeconds(delay, "delay");
        jdbc.update("""
                UPDATE message_outbox
                SET status = 'PENDING', available_at = clock_timestamp() + (? * interval '1 second'),
                    lease_token = NULL, lease_until = NULL
                WHERE id = ? AND message_id = ? AND status = 'IN_FLIGHT' AND lease_token = ?
                """, seconds, entry.id(), entry.messageId(), entry.leaseToken());
    }

    public Optional<StoredMessage> claimMessage(UUID id, Duration lease) {
        Objects.requireNonNull(id, "id");
        double leaseSeconds = positiveSeconds(lease, "lease");
        UUID token = UUID.randomUUID();
        List<StoredMessage> results = jdbc.query("""
                UPDATE messages
                SET status = 'SUBMITTING', attempt_count = attempt_count + 1,
                    lease_token = ?, lease_until = clock_timestamp() + (? * interval '1 second'),
                    updated_at = clock_timestamp()
                WHERE id = ? AND status IN ('PENDING', 'RETRY')
                  AND next_attempt_at <= clock_timestamp() AND expires_at > clock_timestamp()
                RETURNING *
                """, MESSAGE_MAPPER, token, leaseSeconds, id);
        return results.stream().findFirst();
    }

    public void accept(StoredMessage message, String providerId) {
        requireClaim(message);
        requireText(providerId, "providerId");
        inTransaction(() -> {
            lockProvider(providerId);
            List<StoredMessage> existing = jdbc.query("SELECT * FROM messages WHERE id = ? FOR UPDATE",
                    MESSAGE_MAPPER, message.id());
            if (existing.isEmpty()) {
                return null;
            }
            StoredMessage current = existing.getFirst();
            if ((current.providerId() != null && !current.providerId().equals(providerId))
                    || providerBelongsToAnotherMessage(providerId, current.id())) {
                return null;
            }
            boolean currentClaim = "SUBMITTING".equals(current.status())
                    && message.leaseToken().equals(current.leaseToken());
            // Recovery quarantines the uncertain effect but cannot invalidate a
            // later definitive acceptance response from that same attempt. UNKNOWN
            // is never claimed again; the count also fences any older attempt.
            boolean lateKnownOutcome = "UNKNOWN".equals(current.status())
                    && message.attemptCount() == current.attemptCount();
            if (currentClaim || lateKnownOutcome) {
                jdbc.update("""
                        UPDATE messages
                        SET status = 'ACCEPTED', provider_id = ?, next_attempt_at = NULL,
                            last_error_code = NULL, lease_token = NULL, lease_until = NULL,
                            updated_at = clock_timestamp()
                        WHERE id = ?
                        """, providerId, current.id());
            }
            // A webhook may already have advanced the record. Never downgrade it,
            // but reconcile older callbacks whose provider ID is now known.
            if (currentClaim || lateKnownOutcome || providerId.equals(current.providerId())) {
                reconcileInbox(providerId);
            }
            return null;
        });
    }

    /** Only call for a provider result that positively permits a new attempt. */
    public void retry(StoredMessage message, String errorCode, Duration delay) {
        requireClaim(message);
        double seconds = nonnegativeSeconds(delay, "delay");
        inTransaction(() -> {
            List<RetrySchedule> schedules = jdbc.query("""
                    UPDATE messages
                    SET status = 'RETRY', last_error_code = ?,
                        next_attempt_at = clock_timestamp() + (? * interval '1 second'),
                        lease_token = NULL, lease_until = NULL, updated_at = clock_timestamp()
                    WHERE id = ? AND status = 'SUBMITTING' AND lease_token = ?
                      AND provider_id IS NULL
                    RETURNING attempt_count, next_attempt_at
                    """, (rs, row) -> new RetrySchedule(rs.getInt("attempt_count") + 1,
                    rs.getTimestamp("next_attempt_at").toInstant()), errorCode, seconds,
                    message.id(), message.leaseToken());
            for (RetrySchedule schedule : schedules) {
                jdbc.update("""
                        INSERT INTO message_outbox (id, message_id, attempt_number, available_at)
                        VALUES (?, ?, ?, ?)
                        """, UUID.randomUUID(), message.id(), schedule.attemptNumber(),
                        timestamp(schedule.availableAt()));
            }
            return null;
        });
    }

    /**
     * Gives back a claimed message without a provider call (sender daily limit reached,
     * sender paused). It does not count as an attempt: attempt_count is refunded, so a
     * long wait for capacity never exhausts MAX_ATTEMPTS.
     */
    public void defer(StoredMessage message, String reasonCode, Duration delay) {
        requireClaim(message);
        double seconds = nonnegativeSeconds(delay, "delay");
        inTransaction(() -> {
            List<RetrySchedule> schedules = jdbc.query("""
                    UPDATE messages
                    SET status = 'RETRY', last_error_code = ?,
                        attempt_count = GREATEST(attempt_count - 1, 0),
                        next_attempt_at = clock_timestamp() + (? * interval '1 second'),
                        lease_token = NULL, lease_until = NULL, updated_at = clock_timestamp()
                    WHERE id = ? AND status = 'SUBMITTING' AND lease_token = ?
                      AND provider_id IS NULL
                    RETURNING attempt_count, next_attempt_at
                    """, (rs, row) -> new RetrySchedule(rs.getInt("attempt_count") + 1,
                    rs.getTimestamp("next_attempt_at").toInstant()),
                    reasonCode, seconds, message.id(), message.leaseToken());
            for (RetrySchedule schedule : schedules) {
                // No provider call consumed this attempt. Reuse its outbox number so
                // claimOutbox still matches attempt_count + 1, and fence any publisher
                // that was recording the previous queue publication concurrently.
                jdbc.update("""
                        INSERT INTO message_outbox (id, message_id, attempt_number, available_at)
                        VALUES (?, ?, ?, ?)
                        ON CONFLICT (message_id, attempt_number) DO UPDATE
                        SET status = 'PENDING', available_at = EXCLUDED.available_at,
                            lease_token = NULL, lease_until = NULL, published_at = NULL
                        """, UUID.randomUUID(), message.id(), schedule.attemptNumber(),
                        timestamp(schedule.availableAt()));
            }
            return null;
        });
    }

    /** Status of up to 500 messages, for callers that reconcile their own records. */
    public List<Map<String, Object>> lookup(List<UUID> ids) {
        Objects.requireNonNull(ids, "ids");
        if (ids.isEmpty()) return List.of();
        if (ids.size() > 500) throw new IllegalArgumentException("At most 500 ids per lookup");
        return jdbc.query("""
                SELECT id, campaign_id, status, provider_id, attempt_count, last_error_code,
                       sender_id, expires_at, updated_at
                FROM messages WHERE id = ANY (?)
                """, ps -> ps.setArray(1, ps.getConnection().createArrayOf("uuid", ids.toArray())),
                (rs, row) -> {
                    Map<String, Object> out = new LinkedHashMap<>();
                    out.put("id", rs.getObject("id", UUID.class));
                    out.put("campaignId", rs.getString("campaign_id"));
                    out.put("status", rs.getString("status"));
                    out.put("providerId", rs.getString("provider_id"));
                    out.put("attemptCount", rs.getInt("attempt_count"));
                    out.put("lastErrorCode", rs.getString("last_error_code"));
                    out.put("senderId", rs.getString("sender_id"));
                    out.put("expiresAt", rs.getTimestamp("expires_at").toInstant());
                    out.put("updatedAt", rs.getTimestamp("updated_at").toInstant());
                    return out;
                });
    }

    public void finish(StoredMessage message, String status, String errorCode) {
        requireClaim(message);
        if (!"FAILED".equals(status) && !"UNKNOWN".equals(status)) {
            throw new IllegalArgumentException("finish status must be FAILED or UNKNOWN");
        }
        jdbc.update("""
                UPDATE messages
                SET status = ?, last_error_code = ?, next_attempt_at = NULL,
                    lease_token = NULL, lease_until = NULL, updated_at = clock_timestamp()
                WHERE id = ? AND status = 'SUBMITTING' AND lease_token = ?
                """, status, errorCode, message.id(), message.leaseToken());
    }

    /**
     * Resolves identity before applying a status. Delivery/read evidence is monotonic;
     * a failed delivery is recorded but never creates another send automatically.
     */
    public void webhook(WebhookEvent event) {
        Objects.requireNonNull(event, "event");
        if (event.providerId() == null || event.providerId().isBlank() || event.status() == null) {
            return;
        }
        String incoming = event.status().toUpperCase(Locale.ROOT);
        if (!List.of("SENT", "DELIVERED", "READ", "FAILED").contains(incoming)) {
            return;
        }
        inTransaction(() -> {
            // Both acceptance and webhook resolution take this lock first. Without
            // it, each could miss the other's uncommitted provider-ID correlation.
            lockProvider(event.providerId());
            List<StoredMessage> candidates = event.messageId() == null
                    ? jdbc.query("SELECT * FROM messages WHERE provider_id = ? FOR UPDATE",
                    MESSAGE_MAPPER, event.providerId())
                    : jdbc.query("SELECT * FROM messages WHERE id = ? FOR UPDATE",
                    MESSAGE_MAPPER, event.messageId());
            if (candidates.isEmpty()) {
                if (event.messageId() == null) {
                    jdbc.update("""
                            INSERT INTO message_webhook_inbox
                                (event_key, provider_id, status, error_code, occurred_at)
                            VALUES (?, ?, ?, ?, ?) ON CONFLICT (event_key) DO NOTHING
                            """, eventKey(null, event, incoming), event.providerId(), incoming,
                            event.errorCode(), timestamp(event.occurredAt()));
                }
                return null;
            }
            StoredMessage message = candidates.getFirst();
            if (message.providerId() != null && !message.providerId().equals(event.providerId())) {
                return null;
            }
            // A UUID from a callback must not attach a provider ID already belonging
            // to another logical delivery, including when the local ID was absent.
            if (providerBelongsToAnotherMessage(event.providerId(), message.id())) {
                return null;
            }
            int inserted = jdbc.update("""
                    INSERT INTO message_webhook_events
                        (event_key, message_id, provider_id, status, error_code, occurred_at)
                    VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT (event_key) DO NOTHING
                    """, eventKey(message.id(), event, incoming), message.id(), event.providerId(),
                    incoming, event.errorCode(), timestamp(event.occurredAt()));
            if (inserted == 0) {
                return null;
            }
            String nextStatus = mergeStatus(message.status(), incoming);
            String error = "FAILED".equals(nextStatus) && "FAILED".equals(incoming)
                    ? event.errorCode() : null;
            jdbc.update("""
                    UPDATE messages
                    SET provider_id = ?, status = ?, next_attempt_at = NULL,
                        lease_token = NULL, lease_until = NULL,
                        last_error_code = CASE WHEN ? = 'FAILED' AND ? <> 'FAILED'
                            THEN last_error_code ELSE ? END,
                        updated_at = clock_timestamp()
                    WHERE id = ?
                    """, event.providerId(), nextStatus, nextStatus, incoming, error, message.id());
            if (message.providerId() == null) {
                // An internal-ID callback can establish the correlation even when
                // the acceptance response was lost. Replay any earlier evidence.
                reconcileInbox(event.providerId());
            }
            return null;
        });
    }

    public int recover() {
        return inTransaction(() -> {
            int uncertain = jdbc.update("""
                    UPDATE messages
                    SET status = 'UNKNOWN', last_error_code = 'SUBMISSION_LEASE_EXPIRED',
                        next_attempt_at = NULL, lease_token = NULL, lease_until = NULL,
                        updated_at = clock_timestamp()
                    WHERE status = 'SUBMITTING' AND lease_until <= statement_timestamp()
                    """);
            int expired = Objects.requireNonNull(jdbc.queryForObject("""
                    WITH expired AS (
                        UPDATE messages
                        SET status = 'EXPIRED', next_attempt_at = NULL,
                            last_error_code = 'MESSAGE_EXPIRED', updated_at = clock_timestamp()
                        WHERE status IN ('PENDING', 'RETRY') AND expires_at <= statement_timestamp()
                        RETURNING id
                    ), cancelled AS (
                        UPDATE message_outbox o
                        SET status = 'CANCELLED', lease_token = NULL, lease_until = NULL
                        FROM expired e WHERE e.id = o.message_id
                          AND o.status IN ('PENDING', 'IN_FLIGHT')
                        RETURNING o.id
                    ) SELECT count(*) FROM expired
                    """, Integer.class));
            return uncertain + expired;
        });
    }

    /**
     * Reserves one globally serialized slot. The caller waits before claiming the
     * message and starting its submission lease, so pacing never consumes that lease.
     */
    public Duration reserveRate(String scope, int messagesPerSecond) {
        requireText(scope, "scope");
        if (messagesPerSecond <= 0) {
            throw new IllegalArgumentException("messagesPerSecond must be positive");
        }
        double intervalSeconds = 1.0 / messagesPerSecond;
        return inTransaction(() -> {
            jdbc.update("""
                    INSERT INTO message_rate_limits (scope, next_slot_at)
                    VALUES (?, clock_timestamp()) ON CONFLICT (scope) DO NOTHING
                    """, scope);
            return jdbc.queryForObject("""
                    UPDATE message_rate_limits
                    SET next_slot_at = GREATEST(next_slot_at, clock_timestamp()) + (? * interval '1 second')
                    WHERE scope = ?
                    RETURNING next_slot_at - (? * interval '1 second') AS assigned_at,
                              clock_timestamp() AS database_now
                    """, (rs, row) -> {
                Duration delay = Duration.between(rs.getTimestamp("database_now").toInstant(),
                        rs.getTimestamp("assigned_at").toInstant());
                return delay.isNegative() ? Duration.ZERO : delay;
            }, intervalSeconds, scope, intervalSeconds);
        });
    }

    public Map<String, Long> stats(String campaignId) {
        Map<String, Long> result = new LinkedHashMap<>();
        STATUSES.forEach(status -> result.put(status, 0L));
        String sql = "SELECT status, count(*) AS amount FROM messages"
                + (campaignId == null ? "" : " WHERE campaign_id = ?") + " GROUP BY status";
        Object[] parameters = campaignId == null ? new Object[0] : new Object[]{campaignId};
        jdbc.query(sql, rs -> {
            result.put(rs.getString("status"), rs.getLong("amount"));
        }, parameters);
        return result;
    }

    public Optional<StoredMessage> get(UUID id) {
        Objects.requireNonNull(id, "id");
        return jdbc.query("SELECT * FROM messages WHERE id = ?", MESSAGE_MAPPER, id).stream().findFirst();
    }

    private static String mergeStatus(String current, String incoming) {
        if ("READ".equals(current) || "READ".equals(incoming)) {
            return "READ";
        }
        if ("DELIVERED".equals(current) || "DELIVERED".equals(incoming)) {
            return "DELIVERED";
        }
        if ("FAILED".equals(current) || "FAILED".equals(incoming)) {
            return "FAILED";
        }
        return "SENT";
    }

    private String normalizeTemplate(String templateJson) {
        requireText(templateJson, "templateJson");
        try {
            JsonNode tree = mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS)
                    .readTree(templateJson);
            if (tree == null || !tree.isObject()) {
                throw new IllegalArgumentException("templateJson must be a JSON object");
            }
            return mapper.writeValueAsString(tree);
        } catch (JsonProcessingException error) {
            throw new IllegalArgumentException("templateJson must be valid JSON", error);
        }
    }

    private String eventKey(UUID messageId, WebhookEvent event, String status) {
        try {
            byte[] identity = mapper.writeValueAsBytes(Arrays.asList(messageId == null ? null : messageId.toString(),
                    event.providerId(), status, event.errorCode(),
                    event.occurredAt() == null ? null : event.occurredAt().toString()));
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(identity));
        } catch (JsonProcessingException | NoSuchAlgorithmException error) {
            throw new IllegalStateException("Cannot calculate webhook identity", error);
        }
    }

    private void lockProvider(String providerId) {
        jdbc.query("SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", rs -> { }, providerId);
    }

    private boolean providerBelongsToAnotherMessage(String providerId, UUID messageId) {
        return Boolean.TRUE.equals(jdbc.queryForObject("""
                SELECT EXISTS (SELECT 1 FROM messages WHERE provider_id = ? AND id <> ?)
                """, Boolean.class, providerId, messageId));
    }

    private void reconcileInbox(String providerId) {
        List<PendingWebhook> pending = jdbc.query("""
                SELECT * FROM message_webhook_inbox WHERE provider_id = ?
                ORDER BY received_at, event_key FOR UPDATE
                """, (rs, row) -> {
            Timestamp occurredAt = rs.getTimestamp("occurred_at");
            return new PendingWebhook(rs.getString("event_key"), new WebhookEvent(null,
                    rs.getString("provider_id"), rs.getString("status"), rs.getString("error_code"),
                    occurredAt == null ? null : occurredAt.toInstant()));
        }, providerId);
        for (PendingWebhook item : pending) {
            // TransactionTemplate joins this transaction, preserving all-or-nothing
            // movement from the unmatched inbox to the correlated event ledger.
            webhook(item.event());
            jdbc.update("DELETE FROM message_webhook_inbox WHERE event_key = ?", item.key());
        }
    }

    private <T> T inTransaction(Supplier<T> operation) {
        return transactions.execute(status -> operation.get());
    }

    private static void requireClaim(StoredMessage message) {
        Objects.requireNonNull(message, "message");
        Objects.requireNonNull(message.id(), "message id");
        Objects.requireNonNull(message.leaseToken(), "message leaseToken");
    }

    private static void requireText(String value, String name) {
        if (value == null || value.isBlank()) {
            throw new IllegalArgumentException(name + " must not be blank");
        }
    }

    private static Timestamp timestamp(Instant instant) {
        return instant == null ? null : Timestamp.from(instant);
    }

    private static double positiveSeconds(Duration duration, String name) {
        double seconds = nonnegativeSeconds(duration, name);
        if (seconds == 0) {
            throw new IllegalArgumentException(name + " must be positive");
        }
        return seconds;
    }

    private static double nonnegativeSeconds(Duration duration, String name) {
        Objects.requireNonNull(duration, name);
        if (duration.isNegative()) {
            throw new IllegalArgumentException(name + " must not be negative");
        }
        return duration.getSeconds() + duration.getNano() / 1_000_000_000.0;
    }

    private record PreparedMessage(int index, NewMessage message, String templateJson) {
    }

    private record RetrySchedule(int attemptNumber, Instant availableAt) {
    }

    private record PendingWebhook(String key, WebhookEvent event) {
    }
}
