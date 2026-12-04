package com.example.messaging.rcs;

import com.example.messaging.gateway.Outcome;
import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.gateway.SendResult;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.NewMessage;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.transaction.support.TransactionTemplate;

import javax.sql.DataSource;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static com.example.messaging.rcs.RcsPilot.Reservation.*;
import static org.junit.jupiter.api.Assertions.*;

class RcsPilotIntegrationTest {
    private static final String CAMPAIGN = "rcs-pilot-test";
    private static final String PHONE = "+12025550101";
    private static final String SECOND_PHONE = "+12025550102";
    private static final String OTHER_PHONE = "+12025550103";
    private static final String BODY = "Mensagem de teste RCS autorizada.";
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private final ObjectMapper mapper = new ObjectMapper();
    private JdbcTemplate jdbc;
    private MessageStore store;

    @BeforeAll
    static void start() throws Exception {
        postgres = EmbeddedPostgres.builder().setPort(0).setServerConfig("unix_socket_directories", "").start();
        dataSource = postgres.getPostgresDatabase();
        Flyway.configure().dataSource(dataSource).load().migrate();
    }

    @AfterAll
    static void stop() throws Exception {
        if (postgres != null) postgres.close();
    }

    @BeforeEach
    void reset() {
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("TRUNCATE rcs_pilot_budgets, rcs_callback_receipts, message_webhook_inbox, "
                + "message_webhook_events, message_outbox, messages, message_rate_limits CASCADE");
        store = new MessageStore(jdbc, mapper);
    }

    @Test
    void restartPreservesBudgetAndRecipientOrderDoesNotChangeItsIdentity() {
        RcsPilot original = initialized(environment(2));
        assertEquals(RESERVED, original.reserve());

        MockEnvironment reordered = environment(2).withProperty("messaging.rcs.pilot.recipients", SECOND_PHONE + ", " + PHONE);
        RcsPilot restarted = initialized(reordered);
        assertEquals(1L, restarted.usedRequests());
        assertEquals(RESERVED, restarted.reserve());
        assertEquals(EXHAUSTED, original.reserve());
        assertEquals(2L, original.usedRequests());
    }

    @Test
    void modifiedRecipientsBodyAndCeilingCannotChangeThePersistedPilot() {
        RcsPilot original = initialized(environment(2));
        assertEquals(RESERVED, original.reserve());
        List<MockEnvironment> variants = List.of(
                environment(2).withProperty("messaging.rcs.pilot.recipients", PHONE + "," + OTHER_PHONE),
                environment(2).withProperty("messaging.rcs.pilot.body", BODY + " Alterada."),
                environment(3), environment(1));
        for (MockEnvironment variant : variants) {
            RcsPilot changed = pilot(variant);
            assertThrows(IllegalStateException.class, changed::initialize);
            assertEquals(CONFIG_MISMATCH, changed.reserve());
            assertThrows(IllegalStateException.class, changed::usedRequests);
        }
        assertEquals(1L, original.usedRequests());
        assertEquals(RESERVED, original.reserve());
        assertEquals(EXHAUSTED, original.reserve());
    }

    @Test
    void concurrentInstancesCannotSpendBeyondTheCommittedCeiling() throws Exception {
        RcsPilot original = initialized(environment(10));
        var start = new CountDownLatch(1);
        var executor = Executors.newVirtualThreadPerTaskExecutor();
        try {
            List<Future<RcsPilot.Reservation>> futures = new ArrayList<>();
            for (int i = 0; i < 40; i++) {
                futures.add(executor.submit(() -> {
                    RcsPilot otherInstance = pilot(environment(10));
                    start.await();
                    return otherInstance.reserve();
                }));
            }
            start.countDown();
            int reserved = 0;
            int exhausted = 0;
            for (Future<RcsPilot.Reservation> future : futures) {
                var result = future.get(15, TimeUnit.SECONDS);
                if (result == RESERVED) reserved++;
                else if (result == EXHAUSTED) exhausted++;
                else fail("Unexpected configuration mismatch");
            }
            assertEquals(10, reserved);
            assertEquals(30, exhausted);
            assertEquals(10L, original.usedRequests());
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS));
        }
    }

    @Test
    void conflictingConcurrentInitializationAcceptsOnlyOneScope() throws Exception {
        var start = new CountDownLatch(1);
        var executor = Executors.newVirtualThreadPerTaskExecutor();
        try {
            var first = executor.submit(() -> initializeAfter(start, environment(2)));
            var second = executor.submit(() -> initializeAfter(start,
                    environment(2).withProperty("messaging.rcs.pilot.body", "Outro texto autorizado.")));
            start.countDown();
            assertNotEquals(first.get(10, TimeUnit.SECONDS), second.get(10, TimeUnit.SECONDS));
            assertEquals(1L, count("rcs_pilot_budgets"));
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS));
        }
    }

    @Test
    void aCallerRollbackCannotRefundAReservationOrRemoveInitialization() {
        RcsPilot pilot = pilot(environment(1));
        var outer = new TransactionTemplate(new DataSourceTransactionManager(dataSource));
        assertThrows(IllegalStateException.class, () -> outer.executeWithoutResult(transaction -> {
            pilot.initialize();
            assertEquals(RESERVED, pilot.reserve());
            throw new IllegalStateException("Synthetic failure after the external invocation could have begun");
        }));
        assertEquals(1L, pilot.usedRequests());
        assertEquals(EXHAUSTED, pilot.reserve());
    }

    @Test
    void missingBudgetFailsClosedAndDatabaseRejectsInvalidCounters() {
        RcsPilot missing = pilot(environment(2));
        assertEquals(CONFIG_MISMATCH, missing.reserve());
        assertThrows(IllegalStateException.class, missing::usedRequests);
        assertEquals(0L, count("rcs_pilot_budgets"));
        missing.initialize();
        assertThrows(DataIntegrityViolationException.class,
                () -> jdbc.update("UPDATE rcs_pilot_budgets SET used_requests = 3"));
        assertThrows(DataIntegrityViolationException.class,
                () -> jdbc.update("UPDATE rcs_pilot_budgets SET used_requests = -1"));
        assertEquals(0L, missing.usedRequests());
    }

    @Test
    void guardRejectsOtherChannelBacklogScopeAndIdentityBeforeSpending() {
        RcsPilot pilot = initialized(environment(3));
        AtomicInteger calls = new AtomicInteger();
        var gateway = gateway(counting(calls), pilot);
        UUID wrongCampaign = enqueue("old-campaign", PHONE, payload());
        assertRejected(gateway.send(wrongCampaign, PHONE, payload()), "RCS_PILOT_CAMPAIGN_NOT_ALLOWED");
        UUID wrongRecipient = enqueue(CAMPAIGN, OTHER_PHONE, payload());
        assertRejected(gateway.send(wrongRecipient, OTHER_PHONE, payload()), "RCS_PILOT_RECIPIENT_NOT_ALLOWED");
        ObjectNode otherBody = payload().put("body", "Outro texto.");
        UUID wrongBody = enqueue(CAMPAIGN, SECOND_PHONE, otherBody);
        assertRejected(gateway.send(wrongBody, SECOND_PHONE, otherBody), "RCS_PILOT_BODY_NOT_ALLOWED");
        ObjectNode whatsapp = mapper.createObjectNode().put("name", "hello_world");
        whatsapp.putObject("language").put("code", "en_US");
        UUID whatsappId = enqueue("old-whatsapp", PHONE, whatsapp);
        assertRejected(gateway.send(whatsappId, PHONE, whatsapp), "RCS_INVALID_PAYLOAD");
        assertRejected(gateway.send(UUID.randomUUID(), PHONE, payload()), "RCS_MESSAGE_NOT_FOUND");
        assertRejected(gateway.send(null, PHONE, payload()), "RCS_MESSAGE_NOT_FOUND");
        assertEquals(0, calls.get());
        assertEquals(0L, pilot.usedRequests());
    }

    @Test
    void guardUsesExactStoredRecipientAndPayload() {
        RcsPilot pilot = initialized(environment(3));
        AtomicInteger calls = new AtomicInteger();
        var gateway = gateway(counting(calls), pilot);
        UUID id = enqueue(CAMPAIGN, PHONE, payload());
        assertRejected(gateway.send(id, SECOND_PHONE, payload()), "RCS_MESSAGE_MISMATCH");
        assertRejected(gateway.send(id, PHONE, payload().put("body", "Alterado.")), "RCS_MESSAGE_MISMATCH");
        assertRejected(gateway.send(id, PHONE, null), "RCS_MESSAGE_MISMATCH");
        assertEquals(0L, pilot.usedRequests());
        assertEquals(0, calls.get());
        assertEquals(Outcome.ACCEPTED, gateway.send(id, PHONE, payload()).outcome());
        assertEquals(1L, pilot.usedRequests());
        assertEquals(1, calls.get());
    }

    @Test
    void unknownRetryableAndExceptionsEachRetainTheirPermit() {
        RcsPilot pilot = initialized(environment(3));
        UUID id = enqueue(CAMPAIGN, PHONE, payload());
        AtomicInteger calls = new AtomicInteger();
        var gateway = gateway((messageId, recipient, body) -> switch (calls.incrementAndGet()) {
            case 1 -> new SendResult(Outcome.UNKNOWN, null, "SYNTHETIC_TIMEOUT", null);
            case 2 -> new SendResult(Outcome.RETRYABLE, null, "SYNTHETIC_THROTTLE", null);
            default -> throw new IllegalStateException("Synthetic provider failure");
        }, pilot);
        assertEquals(Outcome.UNKNOWN, gateway.send(id, PHONE, payload()).outcome());
        assertEquals(Outcome.RETRYABLE, gateway.send(id, PHONE, payload()).outcome());
        assertThrows(IllegalStateException.class, () -> gateway.send(id, PHONE, payload()));
        assertRejected(gateway.send(id, PHONE, payload()), "RCS_PILOT_BUDGET_EXHAUSTED");
        assertEquals(3, calls.get());
        assertEquals(3L, pilot.usedRequests());
    }

    @Test
    void driftedGatewayCannotInvokeProviderEvenIfItsOwnPolicyAllowsTheMessage() {
        RcsPilot original = initialized(environment(2));
        RcsPilot changed = pilot(environment(2).withProperty("messaging.rcs.pilot.body", "Nova campanha."));
        ObjectNode changedBody = payload().put("body", "Nova campanha.");
        UUID id = enqueue(CAMPAIGN, PHONE, changedBody);
        AtomicInteger calls = new AtomicInteger();
        assertRejected(gateway(counting(calls), changed).send(id, PHONE, changedBody), "RCS_PILOT_CONFIG_MISMATCH");
        assertEquals(0, calls.get());
        assertEquals(0L, original.usedRequests());
    }

    @Test
    void disabledPilotStillRefusesOtherChannelPayloadsWithoutCreatingABudget() {
        RcsPilot disabled = initialized(environment(2).withProperty("messaging.rcs.pilot.enabled", "false"));
        AtomicInteger calls = new AtomicInteger();
        var gateway = gateway(counting(calls), disabled);
        ObjectNode whatsapp = mapper.createObjectNode().put("name", "hello_world");
        UUID bad = enqueue("unbounded-rcs", PHONE, whatsapp);
        assertRejected(gateway.send(bad, PHONE, whatsapp), "RCS_INVALID_PAYLOAD");
        UUID valid = enqueue("unbounded-rcs", SECOND_PHONE, payload());
        assertEquals(Outcome.ACCEPTED, gateway.send(valid, SECOND_PHONE, payload()).outcome());
        assertEquals(1, calls.get());
        assertEquals(0L, count("rcs_pilot_budgets"));
        assertEquals(0L, disabled.usedRequests());
    }

    private MockEnvironment environment(int cap) {
        return new MockEnvironment().withProperty("messaging.mode", "twilio-rcs")
                .withProperty("messaging.rcs.pilot.campaign-id", CAMPAIGN)
                .withProperty("messaging.rcs.pilot.recipients", PHONE + "," + SECOND_PHONE)
                .withProperty("messaging.rcs.pilot.body", BODY)
                .withProperty("messaging.rcs.pilot.max-requests", String.valueOf(cap));
    }

    private RcsPilot pilot(MockEnvironment environment) {
        return new RcsPilot(jdbc, environment, mapper);
    }

    private RcsPilot initialized(MockEnvironment environment) {
        RcsPilot pilot = pilot(environment);
        pilot.initialize();
        return pilot;
    }

    private boolean initializeAfter(CountDownLatch start, MockEnvironment environment) throws InterruptedException {
        start.await();
        try { initialized(environment); return true; }
        catch (IllegalStateException mismatch) { return false; }
    }

    private ObjectNode payload() {
        return mapper.createObjectNode().put("channel", "rcs").put("body", BODY);
    }

    private UUID enqueue(String campaign, String recipient, JsonNode body) {
        return store.enqueue(List.of(new NewMessage(campaign, recipient, body.toString(),
                "synthetic-authorized-test", Instant.now().plusSeconds(3600)))).getFirst();
    }

    private GuardedRcsGateway gateway(ProviderGateway provider, RcsPilot pilot) {
        return new GuardedRcsGateway(provider, store, mapper, pilot);
    }

    private ProviderGateway counting(AtomicInteger calls) {
        return (id, recipient, body) -> {
            calls.incrementAndGet();
            return new SendResult(Outcome.ACCEPTED, "SM" + "1".repeat(32), null, null);
        };
    }

    private long count(String table) {
        return jdbc.queryForObject("SELECT count(*) FROM " + table, Long.class);
    }

    private void assertRejected(SendResult result, String code) {
        assertEquals(Outcome.PERMANENT, result.outcome());
        assertEquals(code, result.errorCode());
        assertNull(result.providerId());
    }
}
