package com.example.messaging.pilot;

import com.example.messaging.Api;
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
import org.springframework.http.MediaType;
import org.springframework.http.converter.json.MappingJackson2HttpMessageConverter;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;

import javax.sql.DataSource;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/** Real persistence and MVC validation with a counting provider that never uses a network. */
class PilotIntegrationTest {
    private static final String CAMPAIGN = "pilot-integration";
    private static final String ALLOWED = "+19995550001";
    private static final String SECOND_ALLOWED = "+19995550002";
    private static final String DISALLOWED = "+19995550003";
    private static final int LIMIT = 3;
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private final ObjectMapper mapper = new ObjectMapper().findAndRegisterModules();
    private JdbcTemplate jdbc;
    private MessageStore store;
    private PilotBudget budget;
    private PilotPolicy policy;
    private MockEnvironment environment;
    private MockMvc mvc;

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
                + "message_rate_limits, meta_pilot_budgets CASCADE");
        store = new MessageStore(jdbc, mapper);
        environment = pilotEnvironment(LIMIT);
        policy = PilotPolicy.from(environment);
        budget = new PilotBudget(jdbc);
        budget.initialize(CAMPAIGN, LIMIT);
        mvc = MockMvcBuilders.standaloneSetup(new Api(store, environment, policy, budget, new com.example.messaging.sender.SenderRegistry(jdbc), com.example.messaging.sender.BmTokens.empty()))
                .setMessageConverters(new MappingJackson2HttpMessageConverter(mapper)).build();
    }

    @Test
    void rejectsTheEntireMixedRecipientBatchBeforeAnyPersistence() throws Exception {
        mvc.perform(post("/v1/messages").contentType(MediaType.APPLICATION_JSON)
                        .content(mapper.writeValueAsBytes(batch(CAMPAIGN, template(), ALLOWED, DISALLOWED))))
                .andExpect(status().isBadRequest())
                .andExpect(jsonPath("$.error").value("PILOT_RECIPIENT_NOT_ALLOWED"));

        assertNothingPersistedOrSpent();
    }

    @Test
    void rejectsWrongCampaignTemplateAndLanguageBeforePersistence() throws Exception {
        assertRejectedBatch(batch("another-campaign", template(), ALLOWED), "PILOT_CAMPAIGN_NOT_ALLOWED");
        ObjectNode wrongName = template();
        wrongName.put("name", "different_template");
        assertRejectedBatch(batch(CAMPAIGN, wrongName, ALLOWED), "PILOT_TEMPLATE_NOT_ALLOWED");
        ObjectNode wrongLanguage = template();
        ((ObjectNode) wrongLanguage.get("language")).put("code", "pt_BR");
        assertRejectedBatch(batch(CAMPAIGN, wrongLanguage, ALLOWED), "PILOT_TEMPLATE_NOT_ALLOWED");
        assertNothingPersistedOrSpent();
    }

    @Test
    void acceptsOnlyAllowedBatchWithoutSpendingUntilTheProviderInvocation() throws Exception {
        mvc.perform(post("/v1/messages").contentType(MediaType.APPLICATION_JSON)
                        .content(mapper.writeValueAsBytes(batch(CAMPAIGN, template(), ALLOWED, SECOND_ALLOWED))))
                .andExpect(status().isAccepted())
                .andExpect(jsonPath("$.mode").value("meta"))
                .andExpect(jsonPath("$.requested").value(2))
                .andExpect(jsonPath("$.messageIds.length()").value(2));

        assertEquals(2L, count("messages"));
        assertEquals(2L, count("message_outbox"));
        assertEquals(0L, budget.used(CAMPAIGN));
    }

    @Test
    void runtimeReportsDurableUsageWithoutAllowlistOrCredentials() throws Exception {
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        var calls = new AtomicInteger();
        gateway(countingProvider(calls)).send(id, ALLOWED, template());

        String body = mvc.perform(get("/v1/runtime"))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.pilotEnabled").value(true))
                .andExpect(jsonPath("$.pilotCampaignId").value(CAMPAIGN))
                .andExpect(jsonPath("$.pilotTemplateName").value("pilot_notice"))
                .andExpect(jsonPath("$.pilotTemplateLanguage").value("en_US"))
                .andExpect(jsonPath("$.pilotMaxRequests").value(LIMIT))
                .andExpect(jsonPath("$.pilotUsedRequests").value(1))
                .andExpect(jsonPath("$.pilotAllowedRecipientsCount").value(2))
                .andReturn().getResponse().getContentAsString();

        assertFalse(body.contains(ALLOWED));
        assertFalse(body.contains(SECOND_ALLOWED));
        assertFalse(body.contains("synthetic-secret-token"));
        assertFalse(body.contains("synthetic-consent"));
        assertEquals(1, calls.get());
    }

    @Test
    void gatewayRejectsStoredBacklogOutsideCampaignRecipientOrTemplateWithoutSpending() {
        var calls = new AtomicInteger();
        var gateway = gateway(countingProvider(calls));
        UUID legacy = enqueue("old-mock-campaign", ALLOWED, template());
        assertRejection(gateway.send(legacy, ALLOWED, template()), "PILOT_CAMPAIGN_NOT_ALLOWED");

        UUID forbiddenRecipient = enqueue(CAMPAIGN, DISALLOWED, template());
        assertRejection(gateway.send(forbiddenRecipient, DISALLOWED, template()), "PILOT_RECIPIENT_NOT_ALLOWED");

        ObjectNode forbiddenTemplate = template();
        forbiddenTemplate.put("name", "old_mock_template");
        UUID forbiddenName = enqueue(CAMPAIGN, ALLOWED, forbiddenTemplate);
        assertRejection(gateway.send(forbiddenName, ALLOWED, forbiddenTemplate), "PILOT_TEMPLATE_NOT_ALLOWED");

        ObjectNode forbiddenLanguage = template();
        ((ObjectNode) forbiddenLanguage.get("language")).put("code", "pt_BR");
        UUID forbiddenLocale = enqueue(CAMPAIGN, SECOND_ALLOWED, forbiddenLanguage);
        assertRejection(gateway.send(forbiddenLocale, SECOND_ALLOWED, forbiddenLanguage), "PILOT_TEMPLATE_NOT_ALLOWED");

        assertEquals(0, calls.get());
        assertEquals(0L, budget.used(CAMPAIGN));
    }

    @Test
    void gatewayRejectsUnknownIdentityAndArgumentsThatDifferFromThePersistedMessage() {
        var calls = new AtomicInteger();
        var gateway = gateway(countingProvider(calls));
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        assertRejection(gateway.send(UUID.randomUUID(), ALLOWED, template()), "PILOT_MESSAGE_NOT_FOUND");
        assertRejection(gateway.send(null, ALLOWED, template()), "PILOT_MESSAGE_NOT_FOUND");
        // The second number is allowed by policy, but belongs to no such message.
        assertRejection(gateway.send(id, SECOND_ALLOWED, template()), "PILOT_MESSAGE_MISMATCH");
        ObjectNode changedComponents = template();
        changedComponents.putArray("components").addObject().put("type", "body");
        assertRejection(gateway.send(id, ALLOWED, changedComponents), "PILOT_MESSAGE_MISMATCH");
        assertRejection(gateway.send(id, ALLOWED, null), "PILOT_MESSAGE_MISMATCH");
        assertEquals(0, calls.get());
        assertEquals(0L, budget.used(CAMPAIGN));
    }

    @Test
    void retriesUnknownResultsAndExceptionsEachRetainTheirPermitAndTheCapBlocksTheNextCall() {
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        var calls = new AtomicInteger();
        var gateway = gateway((messageId, recipient, body) -> {
            return switch (calls.incrementAndGet()) {
                case 1 -> new SendResult(Outcome.RETRYABLE, null, "SYNTHETIC_THROTTLE", Duration.ofSeconds(1));
                case 2 -> new SendResult(Outcome.UNKNOWN, null, "SYNTHETIC_TIMEOUT", null);
                default -> throw new IllegalStateException("synthetic provider exception");
            };
        });

        assertEquals(Outcome.RETRYABLE, gateway.send(id, ALLOWED, template()).outcome());
        assertEquals(1L, budget.used(CAMPAIGN));
        assertEquals(Outcome.UNKNOWN, gateway.send(id, ALLOWED, template()).outcome());
        assertEquals(2L, budget.used(CAMPAIGN));
        assertThrows(IllegalStateException.class, () -> gateway.send(id, ALLOWED, template()));
        assertEquals(3L, budget.used(CAMPAIGN));
        assertRejection(gateway.send(id, ALLOWED, template()), "PILOT_BUDGET_EXHAUSTED");
        assertEquals(3, calls.get());
        assertEquals(3L, budget.used(CAMPAIGN));
    }

    @Test
    void rebuildingTheBudgetAndGatewayKeepsPreviouslySpentPermits() {
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        var calls = new AtomicInteger();
        var provider = countingProvider(calls);
        assertEquals(Outcome.ACCEPTED, gateway(provider).send(id, ALLOWED, template()).outcome());

        var restartedBudget = new PilotBudget(new JdbcTemplate(dataSource));
        restartedBudget.initialize(CAMPAIGN, LIMIT);
        var restartedGateway = new GuardedPilotGateway(provider, store, mapper,
                PilotPolicy.from(pilotEnvironment(LIMIT)), restartedBudget);
        assertEquals(1L, restartedBudget.used(CAMPAIGN));
        assertEquals(Outcome.ACCEPTED, restartedGateway.send(id, ALLOWED, template()).outcome());
        assertEquals(Outcome.ACCEPTED, restartedGateway.send(id, ALLOWED, template()).outcome());
        assertRejection(restartedGateway.send(id, ALLOWED, template()), "PILOT_BUDGET_EXHAUSTED");
        assertEquals(3, calls.get());
        assertEquals(3L, restartedBudget.used(CAMPAIGN));
    }

    @Test
    void gatewayRefusesAConfiguredCeilingThatDiffersFromThePersistedBudget() {
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        var calls = new AtomicInteger();
        var changedPolicy = PilotPolicy.from(pilotEnvironment(LIMIT + 1));
        var gateway = new GuardedPilotGateway(countingProvider(calls), store, mapper, changedPolicy, budget);

        assertRejection(gateway.send(id, ALLOWED, template()), "PILOT_BUDGET_CONFIG_MISMATCH");
        assertEquals(0, calls.get());
        assertEquals(0L, budget.used(CAMPAIGN));
    }

    @Test
    void concurrentGatewayCallsCannotInvokeTheProviderBeyondTheSharedCap() throws Exception {
        UUID id = enqueue(CAMPAIGN, ALLOWED, template());
        var calls = new AtomicInteger();
        var gateway = gateway(countingProvider(calls));
        var start = new CountDownLatch(1);
        var executor = Executors.newVirtualThreadPerTaskExecutor();
        try {
            var results = new ArrayList<java.util.concurrent.Future<SendResult>>();
            for (int i = 0; i < 12; i++) {
                results.add(executor.submit(() -> {
                    start.await();
                    return gateway.send(id, ALLOWED, template());
                }));
            }
            start.countDown();
            int accepted = 0;
            int rejected = 0;
            for (var future : results) {
                SendResult result = future.get(15, TimeUnit.SECONDS);
                if (result.outcome() == Outcome.ACCEPTED) accepted++;
                else {
                    assertRejection(result, "PILOT_BUDGET_EXHAUSTED");
                    rejected++;
                }
            }
            assertEquals(LIMIT, accepted);
            assertEquals(12 - LIMIT, rejected);
            assertEquals(LIMIT, calls.get());
            assertEquals((long) LIMIT, budget.used(CAMPAIGN));
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS));
        }
    }

    private MockEnvironment pilotEnvironment(int limit) {
        return new MockEnvironment()
                .withProperty("messaging.mode", "meta")
                .withProperty("messaging.queue-mode", "sqs")
                .withProperty("messaging.rate", "1")
                .withProperty("messaging.workers", "1")
                .withProperty("messaging.meta.access-token", "synthetic-secret-token")
                .withProperty("messaging.meta.pilot.campaign-id", CAMPAIGN)
                .withProperty("messaging.meta.pilot.recipients", ALLOWED + "," + SECOND_ALLOWED)
                .withProperty("messaging.meta.pilot.template-name", "pilot_notice")
                .withProperty("messaging.meta.pilot.template-language", "en_US")
                .withProperty("messaging.meta.pilot.max-requests", Integer.toString(limit));
    }

    private ObjectNode template() {
        ObjectNode template = mapper.createObjectNode().put("name", "pilot_notice");
        template.putObject("language").put("code", "en_US");
        return template;
    }

    private ObjectNode batch(String campaign, JsonNode template, String... recipients) {
        ObjectNode body = mapper.createObjectNode().put("campaignId", campaign)
                .put("expiresAt", Instant.now().plusSeconds(3600).toString());
        body.set("template", template);
        var values = body.putArray("recipients");
        for (String recipient : recipients) {
            values.addObject().put("phone", recipient).put("consentReference", "synthetic-consent");
        }
        return body;
    }

    private UUID enqueue(String campaign, String recipient, JsonNode template) {
        return store.enqueue(List.of(new NewMessage(campaign, recipient, template.toString(),
                "synthetic-consent", Instant.now().plusSeconds(3600)))).getFirst();
    }

    private GuardedPilotGateway gateway(ProviderGateway delegate) {
        return new GuardedPilotGateway(delegate, store, mapper, policy, budget);
    }

    private ProviderGateway countingProvider(AtomicInteger calls) {
        return (id, recipient, body) -> {
            calls.incrementAndGet();
            return new SendResult(Outcome.ACCEPTED, "synthetic-provider-" + id, null, null);
        };
    }

    private void assertRejectedBatch(ObjectNode batch, String code) throws Exception {
        mvc.perform(post("/v1/messages").contentType(MediaType.APPLICATION_JSON)
                        .content(mapper.writeValueAsBytes(batch)))
                .andExpect(status().isBadRequest()).andExpect(jsonPath("$.error").value(code));
    }

    private void assertNothingPersistedOrSpent() {
        assertEquals(0L, count("messages"));
        assertEquals(0L, count("message_outbox"));
        assertEquals(0L, budget.used(CAMPAIGN));
    }

    private long count(String table) {
        return jdbc.queryForObject("SELECT count(*) FROM " + table, Long.class);
    }

    private void assertRejection(SendResult result, String code) {
        assertEquals(Outcome.PERMANENT, result.outcome());
        assertEquals(code, result.errorCode());
        assertNull(result.providerId());
    }
}
