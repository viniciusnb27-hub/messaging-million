package com.example.messaging.store;

import com.example.messaging.gateway.WebhookEvent;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.core.io.ClassPathResource;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.init.ResourceDatabasePopulator;

import javax.sql.DataSource;
import java.sql.Connection;
import java.sql.PreparedStatement;
import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.Callable;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;

class MessageStoreIntegrationTest {
    private static final Duration LEASE = Duration.ofMinutes(2);
    private static final Instant EXPIRY = Instant.parse("2100-01-01T00:00:00Z");
    private static final Instant EVENT_TIME = Instant.parse("2026-11-10T12:00:00Z");
    private static final String TEMPLATE = "{\"name\":\"match_notice\",\"language\":{\"code\":\"pt_BR\"}}";
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private JdbcTemplate jdbc;
    private MessageStore store;

    @BeforeAll
    static void startPostgres() throws Exception {
        // JDBC uses loopback TCP. Unix sockets are unnecessary and unavailable in
        // some container sandboxes, where PostgreSQL otherwise aborts at startup.
        postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "")
                .start();
        dataSource = postgres.getPostgresDatabase();
        new ResourceDatabasePopulator(new ClassPathResource("db/migration/V1__messaging_schema.sql"),
                new ClassPathResource("db/migration/V4__meta_business_accounts.sql"))
                .execute(dataSource);
    }

    @AfterAll
    static void stopPostgres() throws Exception {
        if (postgres != null) {
            postgres.close();
        }
    }

    @BeforeEach
    void resetDatabase() {
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("TRUNCATE message_webhook_inbox, message_webhook_events, message_outbox, messages, message_rate_limits CASCADE");
        store = new MessageStore(jdbc, new ObjectMapper());
    }

    @Test
    void enqueueIsIdempotentForEquivalentJsonAndKeepsOneOutboxEntry() {
        NewMessage original = message("+5511999990001");
        UUID id = store.enqueue(List.of(original)).getFirst();
        NewMessage reorderedJson = new NewMessage(original.campaignId(), original.recipient(),
                "{\"language\":{\"code\":\"pt_BR\"},\"name\":\"match_notice\"}",
                original.consentReference(), original.expiresAt());

        assertEquals(List.of(id), store.enqueue(List.of(reorderedJson)));
        assertEquals(1L, count("messages"));
        assertEquals(1L, count("message_outbox"));
        assertEquals("PENDING", store.get(id).orElseThrow().status());
    }

    @Test
    void conflictingDuplicateRollsBackTheEntireBatch() {
        NewMessage existing = message("+5511999990001");
        UUID existingId = store.enqueue(List.of(existing)).getFirst();
        NewMessage conflict = new NewMessage(existing.campaignId(), existing.recipient(),
                "{\"name\":\"different_template\"}", existing.consentReference(), existing.expiresAt());

        assertThrows(IdempotencyConflictException.class,
                () -> store.enqueue(List.of(message("+5511999990002"), conflict)));

        assertEquals(1L, count("messages"));
        assertEquals(1L, count("message_outbox"));
        assertEquals(existingId, jdbc.queryForObject("SELECT id FROM messages", UUID.class));
        assertEquals(Boolean.TRUE, jdbc.queryForObject(
                "SELECT template_json = CAST(? AS jsonb) FROM messages WHERE id = ?",
                Boolean.class, existing.templateJson(), existingId));
    }

    @Test
    void conflictingDuplicatesWithinANewBatchLeaveNoPartialWork() {
        NewMessage original = message("+5511999990001");
        NewMessage changedConsent = new NewMessage(original.campaignId(), original.recipient(), TEMPLATE,
                "different-consent-record", original.expiresAt());

        assertThrows(IdempotencyConflictException.class, () -> store.enqueue(List.of(original, changedConsent)));
        assertEquals(0L, count("messages"));
        assertEquals(0L, count("message_outbox"));
    }

    @Test
    void trailingJsonTokensRejectTheEntireEnqueueBatch() {
        NewMessage invalid = new NewMessage("campaign", "+5511999990002",
                "{\"name\":\"first\"} {\"name\":\"second\"}", "consent:2", EXPIRY);

        assertThrows(IllegalArgumentException.class,
                () -> store.enqueue(List.of(message("+5511999990001"), invalid)));

        assertEquals(0L, count("messages"));
        assertEquals(0L, count("message_outbox"));
    }

    @Test
    void simultaneousEnqueuesForTheSameRecipientReturnTheSameId() throws Exception {
        List<UUID> ids = concurrently(8, () -> new MessageStore(new JdbcTemplate(dataSource), new ObjectMapper())
                .enqueue(List.of(message("+5511999990001"))).getFirst());

        assertEquals(1, new HashSet<>(ids).size());
        assertEquals(1L, count("messages"));
        assertEquals(1L, count("message_outbox"));
    }

    @Test
    void outboxClaimSkipsALockedRowWithoutWaitingForItsTransaction() throws Exception {
        store.enqueue(List.of(message("+5511999990001"), message("+5511999990002")));
        UUID lockedId = jdbc.queryForObject("SELECT id FROM message_outbox ORDER BY id LIMIT 1", UUID.class);
        ExecutorService executor = Executors.newSingleThreadExecutor();
        try (Connection connection = dataSource.getConnection()) {
            connection.setAutoCommit(false);
            try (PreparedStatement statement = connection.prepareStatement(
                    "SELECT id FROM message_outbox WHERE id = ? FOR UPDATE")) {
                statement.setObject(1, lockedId);
                try (var result = statement.executeQuery()) {
                    assertTrue(result.next());
                }
                Future<List<OutboxEntry>> future = executor.submit(() -> store.claimOutbox(10, LEASE));
                List<OutboxEntry> claimed;
                try {
                    claimed = future.get(5, TimeUnit.SECONDS);
                } finally {
                    connection.rollback();
                }
                assertEquals(1, claimed.size());
                assertNotEquals(lockedId, claimed.getFirst().id());
            } finally {
                connection.rollback();
            }
        } finally {
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(5, TimeUnit.SECONDS));
        }
        assertEquals(lockedId, store.claimOutbox(10, LEASE).getFirst().id());
    }

    @Test
    void expiredOutboxLeaseCanBeReclaimedAndOldTokenCannotMutateIt() {
        store.enqueue(List.of(message("+5511999990001")));
        OutboxEntry first = store.claimOutbox(1, LEASE).getFirst();
        jdbc.update("UPDATE message_outbox SET lease_until = clock_timestamp() - interval '1 second' WHERE id = ?",
                first.id());
        OutboxEntry current = store.claimOutbox(1, LEASE).getFirst();
        assertEquals(first.id(), current.id());
        assertNotEquals(first.leaseToken(), current.leaseToken());

        store.markPublished(first);
        store.releaseOutbox(first, Duration.ZERO);

        assertEquals("IN_FLIGHT", outboxStatus(current.id()));
        assertEquals(current.leaseToken(), jdbc.queryForObject(
                "SELECT lease_token FROM message_outbox WHERE id = ?", UUID.class, current.id()));
        store.markPublished(current);
        assertEquals("PUBLISHED", outboxStatus(current.id()));
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
    }

    @Test
    void mixedOutboxSchedulesPrioritizeExpiredLeasesAndRespectOneGlobalLimit() {
        store.enqueue(List.of(message("+5511999990001"), message("+5511999990002"),
                message("+5511999990003")));
        List<OutboxEntry> initial = store.claimOutbox(3, LEASE);
        OutboxEntry oldestExpired = initial.get(0);
        OutboxEntry newestExpired = initial.get(1);
        OutboxEntry activeLease = initial.get(2);
        jdbc.update("UPDATE message_outbox SET lease_until = statement_timestamp() - interval '10 minutes' WHERE id = ?",
                oldestExpired.id());
        jdbc.update("UPDATE message_outbox SET lease_until = statement_timestamp() - interval '5 minutes' WHERE id = ?",
                newestExpired.id());
        List<UUID> pendingMessages = store.enqueue(List.of(message("+5511999990004"), message("+5511999990005")));
        UUID firstPendingId = jdbc.queryForObject("SELECT id FROM message_outbox WHERE message_id = ?",
                UUID.class, pendingMessages.get(0));
        UUID secondPendingId = jdbc.queryForObject("SELECT id FROM message_outbox WHERE message_id = ?",
                UUID.class, pendingMessages.get(1));
        // Pending work is older by availability, but expired publisher leases
        // must still receive priority across the two independent schedules.
        jdbc.update("UPDATE message_outbox SET available_at = statement_timestamp() - interval '2 days' WHERE id = ?",
                firstPendingId);
        jdbc.update("UPDATE message_outbox SET available_at = statement_timestamp() - interval '1 day' WHERE id = ?",
                secondPendingId);

        List<OutboxEntry> claimed = store.claimOutbox(3, LEASE);

        assertEquals(List.of(oldestExpired.id(), newestExpired.id(), firstPendingId),
                claimed.stream().map(OutboxEntry::id).toList());
        assertEquals(3, new HashSet<>(claimed.stream().map(OutboxEntry::id).toList()).size());
        assertNotEquals(oldestExpired.leaseToken(), claimed.get(0).leaseToken());
        assertNotEquals(newestExpired.leaseToken(), claimed.get(1).leaseToken());
        assertEquals(activeLease.leaseToken(), jdbc.queryForObject(
                "SELECT lease_token FROM message_outbox WHERE id = ?", UUID.class, activeLease.id()));

        List<OutboxEntry> remaining = store.claimOutbox(10, LEASE);
        assertEquals(List.of(secondPendingId), remaining.stream().map(OutboxEntry::id).toList());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
    }

    @Test
    void ineligibleDueOutboxesDoNotConsumeTheLimitBeforeEligibleMessagesAreJoined() {
        List<UUID> ids = store.enqueue(List.of(message("+5511999990001"), message("+5511999990002"),
                message("+5511999990003"), message("+5511999990004"),
                message("+5511999990005"), message("+5511999990006")));
        UUID futurePending = ids.get(0);
        UUID futureRetry = ids.get(1);
        UUID expired = ids.get(2);
        UUID failed = ids.get(3);
        UUID eligiblePending = ids.get(4);
        UUID eligibleRetry = ids.get(5);
        jdbc.update("UPDATE messages SET next_attempt_at = statement_timestamp() + interval '1 hour' WHERE id = ?",
                futurePending);
        jdbc.update("UPDATE messages SET status = 'RETRY', attempt_count = 1, next_attempt_at = statement_timestamp() + interval '1 hour' WHERE id = ?",
                futureRetry);
        jdbc.update("UPDATE message_outbox SET attempt_number = 2 WHERE message_id = ?", futureRetry);
        jdbc.update("UPDATE messages SET expires_at = statement_timestamp() - interval '1 second' WHERE id = ?", expired);
        jdbc.update("UPDATE messages SET status = 'FAILED' WHERE id = ?", failed);
        jdbc.update("UPDATE messages SET status = 'RETRY', attempt_count = 1, next_attempt_at = statement_timestamp() - interval '1 second' WHERE id = ?",
                eligibleRetry);
        jdbc.update("UPDATE message_outbox SET attempt_number = 2 WHERE message_id = ?", eligibleRetry);
        jdbc.update("UPDATE message_outbox SET available_at = statement_timestamp() - interval '2 hours'");
        jdbc.update("UPDATE message_outbox SET available_at = statement_timestamp() - interval '1 hour' WHERE message_id IN (?, ?)",
                eligiblePending, eligibleRetry);

        List<OutboxEntry> claimed = store.claimOutbox(2, LEASE);

        assertEquals(2, claimed.size());
        assertEquals(new HashSet<>(List.of(eligiblePending, eligibleRetry)),
                new HashSet<>(claimed.stream().map(OutboxEntry::messageId).toList()));
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
        assertEquals("PENDING", store.get(futurePending).orElseThrow().status());
        assertEquals("RETRY", store.get(futureRetry).orElseThrow().status());
        assertEquals("PENDING", store.get(expired).orElseThrow().status());
        assertEquals("FAILED", store.get(failed).orElseThrow().status());
    }

    @Test
    void releaseOutboxHonorsItsDelayAndClearsTheLease() {
        store.enqueue(List.of(message("+5511999990001")));
        OutboxEntry entry = store.claimOutbox(1, LEASE).getFirst();

        store.releaseOutbox(entry, Duration.ofHours(1));

        assertEquals("PENDING", outboxStatus(entry.id()));
        assertNull(jdbc.queryForObject("SELECT lease_token FROM message_outbox WHERE id = ?", UUID.class, entry.id()));
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
        jdbc.update("UPDATE message_outbox SET available_at = clock_timestamp() - interval '1 second' WHERE id = ?", entry.id());
        assertEquals(entry.id(), store.claimOutbox(1, LEASE).getFirst().id());
    }

    @Test
    void simultaneousMessageClaimsPermitExactlyOneExternalAttempt() throws Exception {
        UUID id = enqueueAndPublish("+5511999990001");
        List<Optional<StoredMessage>> claims = concurrently(8,
                () -> new MessageStore(new JdbcTemplate(dataSource), new ObjectMapper()).claimMessage(id, LEASE));

        assertEquals(1L, claims.stream().filter(Optional::isPresent).count());
        StoredMessage stored = store.get(id).orElseThrow();
        assertEquals("SUBMITTING", stored.status());
        assertEquals(1, stored.attemptCount());
        assertNotNull(stored.leaseToken());
    }

    @Test
    void deferralRepublishesTheRefundedAttemptAndAllowsASubsequentProviderRetry() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage deferredAttempt = store.claimMessage(id, LEASE).orElseThrow();

        store.defer(deferredAttempt, "BM_EXHAUSTED", Duration.ZERO);

        assertEquals("RETRY", store.get(id).orElseThrow().status());
        assertEquals(0, store.get(id).orElseThrow().attemptCount());
        List<OutboxEntry> deferredOutboxes = store.claimOutbox(10, LEASE);
        assertEquals(1, deferredOutboxes.size(), "A refunded attempt must be publishable again");
        store.markPublished(deferredOutboxes.getFirst());

        StoredMessage resumedAttempt = store.claimMessage(id, LEASE).orElseThrow();
        assertEquals(1, resumedAttempt.attemptCount());
        store.retry(resumedAttempt, "RATE_LIMIT", Duration.ZERO);

        assertEquals(2L, count("message_outbox"));
        List<OutboxEntry> retryOutboxes = store.claimOutbox(10, LEASE);
        assertEquals(1, retryOutboxes.size());
        store.markPublished(retryOutboxes.getFirst());
        StoredMessage retriedAttempt = store.claimMessage(id, LEASE).orElseThrow();
        assertEquals(2, retriedAttempt.attemptCount());
        store.accept(retriedAttempt, "wamid.after-deferral");

        assertEquals("ACCEPTED", store.get(id).orElseThrow().status());
        assertEquals("wamid.after-deferral", store.get(id).orElseThrow().providerId());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
    }

    @Test
    void repeatedDeferralPreservesItsDelayAndFencesThePreviousPublisher() {
        UUID id = store.enqueue(List.of(message("+5511999990001"))).getFirst();
        OutboxEntry previousPublisher = store.claimOutbox(1, LEASE).getFirst();
        // A queue consumer can run before its publisher records the successful publication.
        StoredMessage firstAttempt = store.claimMessage(id, LEASE).orElseThrow();
        store.defer(firstAttempt, "BM_EXHAUSTED", Duration.ofHours(1));

        store.markPublished(previousPublisher);
        store.releaseOutbox(previousPublisher, Duration.ZERO);
        store.defer(firstAttempt, "STALE_DEFERRAL", Duration.ZERO);

        assertEquals(0, store.get(id).orElseThrow().attemptCount());
        assertEquals(1L, count("message_outbox"));
        assertEquals("PENDING", outboxStatus(previousPublisher.id()));
        assertNull(jdbc.queryForObject("SELECT lease_token FROM message_outbox WHERE id = ?",
                UUID.class, previousPublisher.id()));
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());

        jdbc.update("UPDATE messages SET next_attempt_at = clock_timestamp() - interval '1 second' WHERE id = ?", id);
        jdbc.update("UPDATE message_outbox SET available_at = clock_timestamp() - interval '1 second' WHERE message_id = ?", id);
        OutboxEntry currentPublisher = store.claimOutbox(1, LEASE).getFirst();
        store.markPublished(previousPublisher);
        assertEquals("IN_FLIGHT", outboxStatus(currentPublisher.id()));
        store.markPublished(currentPublisher);

        StoredMessage resumedAttempt = store.claimMessage(id, LEASE).orElseThrow();
        store.defer(resumedAttempt, "BM_EXHAUSTED", Duration.ZERO);
        assertEquals(0, store.get(id).orElseThrow().attemptCount());
        assertEquals(1L, count("message_outbox"));
        assertEquals(1, store.claimOutbox(10, LEASE).size());
    }

    @Test
    void retryCreatesExactlyOneFutureOutboxAndPreservesAttemptsWithFencing() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage firstAttempt = store.claimMessage(id, LEASE).orElseThrow();

        store.retry(firstAttempt, "RATE_LIMIT", Duration.ofHours(1));
        store.retry(firstAttempt, "STALE_DUPLICATE", Duration.ZERO);

        StoredMessage retrying = store.get(id).orElseThrow();
        assertEquals("RETRY", retrying.status());
        assertEquals(1, retrying.attemptCount());
        assertEquals(2L, count("message_outbox"));
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());

        jdbc.update("UPDATE messages SET next_attempt_at = clock_timestamp() - interval '1 second' WHERE id = ?", id);
        jdbc.update("UPDATE message_outbox SET available_at = clock_timestamp() - interval '1 second' WHERE message_id = ?", id);
        OutboxEntry retryOutbox = store.claimOutbox(1, LEASE).getFirst();
        store.markPublished(retryOutbox);
        StoredMessage secondAttempt = store.claimMessage(id, LEASE).orElseThrow();
        assertEquals(2, secondAttempt.attemptCount());
        assertNotEquals(firstAttempt.leaseToken(), secondAttempt.leaseToken());

        store.accept(firstAttempt, "wamid.stale");
        store.finish(firstAttempt, "FAILED", "STALE_FAILURE");
        store.retry(firstAttempt, "STALE_RETRY", Duration.ZERO);

        assertEquals("SUBMITTING", store.get(id).orElseThrow().status());
        assertEquals(secondAttempt.leaseToken(), store.get(id).orElseThrow().leaseToken());
        assertEquals(2L, count("message_outbox"));
        store.accept(secondAttempt, "wamid.current");
        assertEquals("ACCEPTED", store.get(id).orElseThrow().status());
        assertEquals("wamid.current", store.get(id).orElseThrow().providerId());
    }

    @Test
    void retryRollsBackTheMessageTransitionWhenItsOutboxInsertFails() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        Timestamp previousNextAttempt = jdbc.queryForObject(
                "SELECT next_attempt_at FROM messages WHERE id = ?", Timestamp.class, id);
        jdbc.update("INSERT INTO message_outbox(id, message_id, attempt_number) VALUES (?, ?, ?)",
                UUID.randomUUID(), id, 2);

        assertThrows(DataIntegrityViolationException.class,
                () -> store.retry(attempt, "RETRY_MUST_ROLL_BACK", Duration.ofMinutes(1)));

        StoredMessage unchanged = store.get(id).orElseThrow();
        assertEquals("SUBMITTING", unchanged.status());
        assertEquals(attempt.leaseToken(), unchanged.leaseToken());
        assertEquals(1, unchanged.attemptCount());
        assertNull(jdbc.queryForObject("SELECT last_error_code FROM messages WHERE id = ?", String.class, id));
        assertEquals(previousNextAttempt, jdbc.queryForObject(
                "SELECT next_attempt_at FROM messages WHERE id = ?", Timestamp.class, id));
        assertEquals(2L, count("message_outbox"));
    }

    @Test
    void expiredSubmissionLeaseIsNotRetriedAndWebhookCanReconcileIt() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        jdbc.update("UPDATE messages SET lease_until = clock_timestamp() - interval '1 second' WHERE id = ?", id);

        assertEquals(1, store.recover());
        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());
        assertNull(store.get(id).orElseThrow().leaseToken());
        assertEquals(0, store.recover());
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
        assertEquals(1L, count("message_outbox"));

        store.retry(attempt, "LATE_ERROR", Duration.ZERO);
        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());
        store.webhook(new WebhookEvent(id, "wamid.reconciled", "delivered", null, EVENT_TIME));
        assertEquals("DELIVERED", store.get(id).orElseThrow().status());
        assertEquals("wamid.reconciled", store.get(id).orElseThrow().providerId());
        assertEquals(1, store.get(id).orElseThrow().attemptCount());
    }

    @Test
    void lateAcceptanceOfTheSameRecoveredAttemptReconcilesUnknown() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        jdbc.update("UPDATE messages SET lease_until = clock_timestamp() - interval '1 second' WHERE id = ?", id);
        assertEquals(1, store.recover());
        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());

        store.accept(attempt, "wamid.late-acceptance");

        StoredMessage reconciled = store.get(id).orElseThrow();
        assertEquals("ACCEPTED", reconciled.status());
        assertEquals("wamid.late-acceptance", reconciled.providerId());
        assertEquals(1, reconciled.attemptCount());
        assertNull(reconciled.leaseToken());
        assertEquals(1L, count("message_outbox"));
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
    }

    @Test
    void lateAcceptanceCannotAttachAnOlderAttemptToANewerUnknownAttempt() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage first = store.claimMessage(id, LEASE).orElseThrow();
        store.retry(first, "RATE_LIMIT", Duration.ZERO);
        store.claimOutbox(10, LEASE).forEach(store::markPublished);
        StoredMessage second = store.claimMessage(id, LEASE).orElseThrow();
        assertEquals(2, second.attemptCount());
        jdbc.update("UPDATE messages SET lease_until = clock_timestamp() - interval '1 second' WHERE id = ?", id);
        assertEquals(1, store.recover());

        store.accept(first, "wamid.stale-first");

        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());
        assertNull(store.get(id).orElseThrow().providerId());
        assertEquals(2, store.get(id).orElseThrow().attemptCount());
        store.accept(second, "wamid.current-second");
        assertEquals("ACCEPTED", store.get(id).orElseThrow().status());
        assertEquals("wamid.current-second", store.get(id).orElseThrow().providerId());
        assertEquals(2L, count("message_outbox"));
    }

    @Test
    void recoveryExpiresOnlyUnsubmittedPendingOrRetryMessages() {
        UUID pendingId = store.enqueue(List.of(message("+5511999990001"))).getFirst();
        UUID retryId = enqueueAndPublish("+5511999990002");
        StoredMessage retryAttempt = store.claimMessage(retryId, LEASE).orElseThrow();
        store.retry(retryAttempt, "RATE_LIMIT", Duration.ofHours(1));
        UUID acceptedId = enqueueAndPublish("+5511999990003");
        store.accept(store.claimMessage(acceptedId, LEASE).orElseThrow(), "wamid.accepted");
        jdbc.update("UPDATE messages SET expires_at = clock_timestamp() - interval '1 second'");

        assertEquals(2, store.recover());

        assertEquals("EXPIRED", store.get(pendingId).orElseThrow().status());
        assertEquals("EXPIRED", store.get(retryId).orElseThrow().status());
        assertEquals("ACCEPTED", store.get(acceptedId).orElseThrow().status());
        assertTrue(store.claimMessage(pendingId, LEASE).isEmpty());
        assertTrue(store.claimMessage(retryId, LEASE).isEmpty());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
    }

    @Test
    void earlyAndRepeatedOutOfOrderWebhooksNeverRegressReadState() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage inFlight = store.claimMessage(id, LEASE).orElseThrow();
        WebhookEvent read = new WebhookEvent(id, "wamid.read", "read", null, EVENT_TIME.plusSeconds(3));

        store.webhook(read);
        store.accept(inFlight, "wamid.read");
        store.webhook(new WebhookEvent(id, "wamid.read", "sent", null, EVENT_TIME));
        store.webhook(new WebhookEvent(id, "wamid.read", "failed", "LATE_FAILURE", EVENT_TIME.plusSeconds(4)));
        store.webhook(new WebhookEvent(id, "wamid.read", "delivered", null, EVENT_TIME.plusSeconds(2)));
        store.webhook(read);

        StoredMessage result = store.get(id).orElseThrow();
        assertEquals("READ", result.status());
        assertEquals("wamid.read", result.providerId());
        assertNull(result.leaseToken());
        assertEquals(1L, jdbc.queryForObject(
                "SELECT count(*) FROM message_webhook_events WHERE message_id = ? AND lower(status) = 'read'",
                Long.class, id));
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertEquals(1L, count("message_outbox"));
    }

    @Test
    void webhookRejectsMismatchedIdentitiesAndCanResolveAKnownProviderId() {
        UUID firstId = enqueueAndPublish("+5511999990001");
        store.accept(store.claimMessage(firstId, LEASE).orElseThrow(), "wamid.first");
        UUID secondId = enqueueAndPublish("+5511999990002");
        store.accept(store.claimMessage(secondId, LEASE).orElseThrow(), "wamid.second");

        store.webhook(new WebhookEvent(secondId, "wamid.first", "read", null, EVENT_TIME));
        store.webhook(new WebhookEvent(UUID.randomUUID(), "wamid.first", "read", null, EVENT_TIME));

        assertEquals("ACCEPTED", store.get(firstId).orElseThrow().status());
        assertEquals("ACCEPTED", store.get(secondId).orElseThrow().status());
        assertEquals("wamid.second", store.get(secondId).orElseThrow().providerId());

        store.webhook(new WebhookEvent(null, "wamid.first", "delivered", null, EVENT_TIME));
        assertEquals("DELIVERED", store.get(firstId).orElseThrow().status());
        assertEquals("ACCEPTED", store.get(secondId).orElseThrow().status());
    }

    @Test
    void callbackWithoutInternalIdIsDurableUntilAcceptanceProvidesTheCorrelation() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        WebhookEvent early = new WebhookEvent(null, "wamid.early-no-id", "delivered", null, EVENT_TIME);

        store.webhook(early);
        store.webhook(early);

        assertEquals("SUBMITTING", store.get(id).orElseThrow().status());
        assertEquals(1L, count("message_webhook_inbox"));
        assertEquals(0L, count("message_webhook_events"));

        store.accept(attempt, "wamid.early-no-id");

        assertEquals("DELIVERED", store.get(id).orElseThrow().status());
        assertEquals("wamid.early-no-id", store.get(id).orElseThrow().providerId());
        assertEquals(0L, count("message_webhook_inbox"));
        assertEquals(1L, count("message_webhook_events"));
    }

    @Test
    void correlatedWebhookReconcilesEarlierInboxEvidenceWhenTheHttpResponseNeverReturns() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        store.finish(attempt, "UNKNOWN", "NETWORK_TIMEOUT");

        store.webhook(new WebhookEvent(null, "wamid.lost-response", "read", null, EVENT_TIME.plusSeconds(2)));
        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());
        assertEquals(1L, count("message_webhook_inbox"));

        store.webhook(new WebhookEvent(id, "wamid.lost-response", "sent", null, EVENT_TIME));

        assertEquals("READ", store.get(id).orElseThrow().status());
        assertEquals("wamid.lost-response", store.get(id).orElseThrow().providerId());
        assertEquals(0L, count("message_webhook_inbox"));
        assertEquals(2L, count("message_webhook_events"));
        assertEquals(1L, count("message_outbox"));
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
    }

    @Test
    void acceptanceAndCallbackWithoutInternalIdCanRaceWithoutLosingDeliveryEvidence() throws Exception {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        AtomicInteger participant = new AtomicInteger();

        concurrently(2, () -> {
            MessageStore independentStore = new MessageStore(new JdbcTemplate(dataSource), new ObjectMapper());
            if (participant.getAndIncrement() == 0) {
                independentStore.accept(attempt, "wamid.concurrent-no-id");
            } else {
                independentStore.webhook(new WebhookEvent(null, "wamid.concurrent-no-id", "delivered", null, EVENT_TIME));
            }
            return null;
        });

        assertEquals("DELIVERED", store.get(id).orElseThrow().status());
        assertEquals("wamid.concurrent-no-id", store.get(id).orElseThrow().providerId());
        assertEquals(0L, count("message_webhook_inbox"));
        assertEquals(1L, count("message_webhook_events"));
    }

    @Test
    void acceptedDeliveryFailureNeverCreatesAnAutomaticRetryButDeliveryEvidenceCanReconcile() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();
        store.accept(attempt, "wamid.failed");
        store.webhook(new WebhookEvent(id, "wamid.failed", "failed", "UNDELIVERABLE", EVENT_TIME));

        store.retry(attempt, "STALE_RETRY", Duration.ZERO);
        store.recover();
        assertEquals("FAILED", store.get(id).orElseThrow().status());
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertTrue(store.claimOutbox(10, LEASE).isEmpty());
        assertEquals(1L, count("message_outbox"));

        store.webhook(new WebhookEvent(id, "wamid.failed", "delivered", null, EVENT_TIME.plusSeconds(1)));
        assertEquals("DELIVERED", store.get(id).orElseThrow().status());
    }

    @Test
    void finishRecordsUnknownWithoutRetryingAndRejectsUnsupportedTerminalStates() {
        UUID id = enqueueAndPublish("+5511999990001");
        StoredMessage attempt = store.claimMessage(id, LEASE).orElseThrow();

        assertThrows(IllegalArgumentException.class, () -> store.finish(attempt, "DELIVERED", null));
        store.finish(attempt, "UNKNOWN", "NETWORK_TIMEOUT");

        assertEquals("UNKNOWN", store.get(id).orElseThrow().status());
        assertNull(store.get(id).orElseThrow().leaseToken());
        assertTrue(store.claimMessage(id, LEASE).isEmpty());
        assertEquals(1L, count("message_outbox"));
    }

    @Test
    void pacingSerializesReservationsAcrossIndependentStoreInstancesUsingDatabaseTime() throws Exception {
        jdbc.update("INSERT INTO message_rate_limits(scope, next_slot_at) VALUES (?, clock_timestamp() + interval '2 minutes')",
                "shared-portfolio");
        Instant before = jdbc.queryForObject(
                "SELECT next_slot_at FROM message_rate_limits WHERE scope = ?", Timestamp.class, "shared-portfolio").toInstant();

        List<Duration> delays = concurrently(8,
                () -> new MessageStore(new JdbcTemplate(dataSource), new ObjectMapper()).reserveRate("shared-portfolio", 10));

        Instant after = jdbc.queryForObject(
                "SELECT next_slot_at FROM message_rate_limits WHERE scope = ?", Timestamp.class, "shared-portfolio").toInstant();
        assertEquals(Duration.ofMillis(800), Duration.between(before, after));
        assertTrue(delays.stream().allMatch(delay -> !delay.isNegative() && !delay.isZero()
                && delay.compareTo(Duration.ofSeconds(121)) < 0));
        assertEquals(1L, count("message_rate_limits"));
        assertThrows(IllegalArgumentException.class, () -> store.reserveRate("shared-portfolio", 0));
    }

    @Test
    void campaignStatsAreScopedAndMissingMessageLookupIsEmpty() {
        UUID firstId = enqueueAndPublish("+5511999990001");
        store.accept(store.claimMessage(firstId, LEASE).orElseThrow(), "wamid.stats");
        store.enqueue(List.of(message("+5511999990002")));
        store.enqueue(List.of(new NewMessage("other-campaign", "+5511999990003", TEMPLATE, "consent:3", EXPIRY)));

        var stats = store.stats("campaign");
        assertEquals(1L, stats.getOrDefault("ACCEPTED", 0L));
        assertEquals(1L, stats.getOrDefault("PENDING", 0L));
        assertEquals(2L, stats.values().stream().mapToLong(Long::longValue).sum());
        assertTrue(store.get(UUID.randomUUID()).isEmpty());
    }

    private UUID enqueueAndPublish(String recipient) {
        UUID id = store.enqueue(List.of(message(recipient))).getFirst();
        for (OutboxEntry entry : store.claimOutbox(100, LEASE)) {
            store.markPublished(entry);
        }
        return id;
    }

    private static NewMessage message(String recipient) {
        return new NewMessage("campaign", recipient, TEMPLATE, "consent:" + recipient, EXPIRY);
    }

    private long count(String table) {
        // Table names are private constants chosen by the tests, never user input.
        return jdbc.queryForObject("SELECT count(*) FROM " + table, Long.class);
    }

    private String outboxStatus(UUID id) {
        return jdbc.queryForObject("SELECT status FROM message_outbox WHERE id = ?", String.class, id);
    }

    private static <T> List<T> concurrently(int count, Callable<T> action) throws Exception {
        CountDownLatch ready = new CountDownLatch(count);
        CountDownLatch start = new CountDownLatch(1);
        ExecutorService executor = Executors.newFixedThreadPool(count);
        List<Future<T>> futures = new ArrayList<>();
        try {
            for (int i = 0; i < count; i++) {
                futures.add(executor.submit(() -> {
                    ready.countDown();
                    if (!start.await(10, TimeUnit.SECONDS)) {
                        throw new IllegalStateException("Concurrent test start barrier timed out");
                    }
                    return action.call();
                }));
            }
            assertTrue(ready.await(10, TimeUnit.SECONDS));
            start.countDown();
            List<T> results = new ArrayList<>();
            for (Future<T> future : futures) {
                results.add(future.get(15, TimeUnit.SECONDS));
            }
            return results;
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(5, TimeUnit.SECONDS));
        }
    }
}
