package com.example.messaging.sender;

import static org.junit.jupiter.api.Assertions.*;

import com.example.messaging.Pipeline;
import com.example.messaging.gateway.MultiSenderMetaGateway;
import com.example.messaging.gateway.Outcome;
import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.gateway.SendResult;
import com.example.messaging.queue.Delivery;
import com.example.messaging.queue.MessageQueue;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.IdempotencyConflictException;
import com.example.messaging.store.NewMessage;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CopyOnWriteArrayList;
import javax.sql.DataSource;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

/** Several BMs: sender routing, per-BM token, daily limit and sender pause. No network. */
class SenderRoutingIntegrationTest {
    private static final String TEMPLATE = "{\"name\":\"oferta_mobimedical\",\"language\":{\"code\":\"pt_BR\"}}";
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private final ObjectMapper mapper = new ObjectMapper();
    private JdbcTemplate jdbc;
    private MessageStore store;
    private SenderRegistry registry;

    @BeforeAll
    static void startPostgres() throws Exception {
        postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "").start();
        dataSource = postgres.getPostgresDatabase();
        Flyway.configure().dataSource(dataSource).load().migrate();
    }

    @AfterAll
    static void stopPostgres() throws Exception {
        if (postgres != null) postgres.close();
    }

    @BeforeEach
    void reset() {
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("TRUNCATE message_webhook_inbox, message_webhook_events, message_outbox, messages, "
                + "message_rate_limits, meta_bm_recipient_usage, meta_senders, meta_business_accounts CASCADE");
        store = new MessageStore(jdbc, mapper);
        registry = new SenderRegistry(jdbc);
    }

    @Test
    void dailyLimitCountsUniqueRecipientsPerBusinessManager() {
        registry.upsertAccount("yatta", "Yatta", 2, true);
        registry.upsertAccount("mobi", "Mobi", 1, true);

        assertEquals(SenderRegistry.DailyOutcome.RESERVED, registry.reserveDaily("yatta", "+5511999990001").outcome());
        assertEquals(SenderRegistry.DailyOutcome.ALREADY_COUNTED, registry.reserveDaily("yatta", "+5511999990001").outcome());
        assertEquals(SenderRegistry.DailyOutcome.RESERVED, registry.reserveDaily("yatta", "+5511999990002").outcome());
        var exhausted = registry.reserveDaily("yatta", "+5511999990003");
        assertEquals(SenderRegistry.DailyOutcome.EXHAUSTED, exhausted.outcome());
        assertTrue(exhausted.retryAfter().compareTo(Duration.ofHours(23)) > 0);
        // Another BM has its own limit.
        assertEquals(SenderRegistry.DailyOutcome.RESERVED, registry.reserveDaily("mobi", "+5511999990003").outcome());
        assertEquals(2, registry.usedToday("yatta"));

        registry.upsertAccount("mobi", "Mobi", 1, false);
        assertEquals(SenderRegistry.DailyOutcome.DISABLED, registry.reserveDaily("mobi", "+5511999990004").outcome());
    }

    @Test
    void senderMustBelongToAKnownBusinessManager() {
        assertThrows(IllegalArgumentException.class,
                () -> registry.upsertSender("1000001", "missing", "2000001", null, 10, "/messages", true));
        assertThrows(IllegalArgumentException.class,
                () -> registry.upsertAccount("Bad Key", null, 10, true));
    }

    @Test
    void pipelineRoutesBySenderAndDefersBeyondTheDailyLimitWithoutSpendingAttempts() throws Exception {
        registry.upsertAccount("yatta", "Yatta", 2, true);
        registry.upsertSender("1000001", "yatta", "2000001", "+55 11 4000-0001", 100, "/messages", true);
        var tokens = BmTokens.parse(mapper, "{\"yatta\":\"token-yatta\"}");
        var calls = new CopyOnWriteArrayList<String>();
        ProviderGateway gateway = new MultiSenderMetaGateway(registry, tokens, null,
                (phone, token, path) -> (id, recipient, template) -> {
                    calls.add(phone + "|" + token + "|" + path + "|" + recipient);
                    return new SendResult(Outcome.ACCEPTED, "wamid." + id, null, null);
                });
        var queue = new RecordingQueue();
        var metrics = new SimpleMeterRegistry();
        var pipeline = new Pipeline(store, queue, gateway, mapper, metrics, 1000, 5, 10,
                "sender-routing-test", Duration.ofSeconds(30), false, registry);
        Instant expiry = Instant.now().plusSeconds(3600);
        List<UUID> ids = store.enqueue(List.of(
                new NewMessage("campanha", "+5511999990001", TEMPLATE, "eva:1", expiry, "1000001"),
                new NewMessage("campanha", "+5511999990002", TEMPLATE, "eva:2", expiry, "1000001"),
                new NewMessage("campanha", "+5511999990003", TEMPLATE, "eva:3", expiry, "1000001")));

        for (UUID id : ids) pipeline.process(new Delivery(id, "receipt-" + id));

        assertEquals(2, calls.size());
        assertTrue(calls.stream().allMatch(call -> call.startsWith("1000001|token-yatta|/messages|")));
        Map<String, Object> deferred = jdbc.queryForMap(
                "SELECT status, attempt_count, last_error_code FROM messages WHERE id = ?", ids.get(2));
        assertEquals("RETRY", deferred.get("status"));
        assertEquals(0, deferred.get("attempt_count"));
        assertEquals("BM_EXHAUSTED", deferred.get("last_error_code"));
        assertEquals(3, queue.acknowledged.size());
        metrics.close();
    }

    @Test
    void pausedSenderKeepsMessagesPendingAndMissingTokenFailsClosed() throws Exception {
        registry.upsertAccount("yatta", null, 100, true);
        registry.upsertSender("1000001", "yatta", "2000001", null, 100, "/messages", false);
        registry.upsertSender("1000002", "yatta", "2000001", null, 100, "/messages", true);
        var gateway = new MultiSenderMetaGateway(registry, BmTokens.empty(), null,
                (phone, token, path) -> (id, recipient, template) -> {
                    throw new AssertionError("No provider call without a token");
                });
        var queue = new RecordingQueue();
        var metrics = new SimpleMeterRegistry();
        var pipeline = new Pipeline(store, queue, gateway, mapper, metrics, 1000, 5, 10,
                "sender-pause-test", Duration.ofSeconds(30), false, registry);
        Instant expiry = Instant.now().plusSeconds(3600);
        UUID paused = store.enqueue(List.of(new NewMessage("c", "+5511999990001", TEMPLATE, "eva:1", expiry, "1000001"))).getFirst();
        UUID noToken = store.enqueue(List.of(new NewMessage("c", "+5511999990002", TEMPLATE, "eva:2", expiry, "1000002"))).getFirst();

        pipeline.process(new Delivery(paused, "receipt-1"));
        pipeline.process(new Delivery(noToken, "receipt-2"));

        assertEquals("PENDING", store.get(paused).orElseThrow().status());
        assertEquals(Duration.ofMinutes(10), queue.postponed.get(paused));
        var failed = jdbc.queryForMap("SELECT status, last_error_code FROM messages WHERE id = ?", noToken);
        assertEquals("FAILED", failed.get("status"));
        assertEquals("BM_TOKEN_MISSING", failed.get("last_error_code"));
        metrics.close();
    }

    @Test
    void duplicateEnqueueWithAnotherSenderIsAConflict() {
        registry.upsertAccount("yatta", null, 100, true);
        registry.upsertSender("1000001", "yatta", "2000001", null, 10, "/messages", true);
        registry.upsertSender("1000002", "yatta", "2000001", null, 10, "/messages", true);
        Instant expiry = Instant.now().plusSeconds(3600);
        UUID first = store.enqueue(List.of(new NewMessage("c", "+5511999990001", TEMPLATE, "eva:1", expiry, "1000001"))).getFirst();
        assertEquals(first, store.enqueue(List.of(new NewMessage("c", "+5511999990001", TEMPLATE, "eva:1", expiry, "1000001"))).getFirst());
        assertThrows(IdempotencyConflictException.class, () -> store.enqueue(List.of(
                new NewMessage("c", "+5511999990001", TEMPLATE, "eva:1", expiry, "1000002"))));
        var lookup = store.lookup(List.of(first));
        assertEquals("1000001", lookup.getFirst().get("senderId"));
    }

    private static final class RecordingQueue implements MessageQueue {
        final List<Delivery> acknowledged = new CopyOnWriteArrayList<>();
        final Map<UUID, Duration> postponed = new ConcurrentHashMap<>();
        @Override public void publish(UUID messageId) {}
        @Override public List<Delivery> receive(int maximum, Duration wait) { return List.of(); }
        @Override public void acknowledge(Delivery delivery) { acknowledged.add(delivery); }
        @Override public void postpone(Delivery delivery, Duration delay) { postponed.put(delivery.messageId(), delay); }
    }
}
