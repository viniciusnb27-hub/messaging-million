package com.example.messaging;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.springframework.test.context.TestContext;
import org.springframework.test.context.TestExecutionListeners;
import org.springframework.test.context.support.AbstractTestExecutionListener;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.time.Instant;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "server.address=127.0.0.1",
        "messaging.mode=mock",
        "messaging.live-enabled=false",
        "messaging.queue-mode=local",
        "messaging.api-key=integration-test-key",
        "messaging.workers-enabled=true",
        "messaging.workers=4",
        "messaging.rate=100",
        "messaging.rate-scope=application-integration-test",
        "messaging.lease-seconds=90",
        "messaging.visibility-seconds=120",
        "messaging.meta.request-timeout-seconds=15",
        "messaging.meta.pilot.enabled=true",
        "messaging.meta.pilot.recipients=invalid-for-live",
        "messaging.meta.pilot.max-requests=invalid-for-live",
        "spring.datasource.hikari.maximum-pool-size=8",
        "spring.flyway.enabled=true"
})
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_CLASS)
@TestExecutionListeners(listeners = ApplicationIntegrationTest.PostgresCleanup.class,
        mergeMode = TestExecutionListeners.MergeMode.MERGE_WITH_DEFAULTS)
class ApplicationIntegrationTest {
    private static final String API_KEY = "integration-test-key";
    private static final EmbeddedPostgres POSTGRES = startPostgres();
    private final HttpClient client = HttpClient.newBuilder()
            .connectTimeout(Duration.ofSeconds(2)).build();

    @LocalServerPort
    private int port;

    @Autowired
    private ObjectMapper mapper;

    private static EmbeddedPostgres startPostgres() {
        try {
            // Only loopback TCP is needed; Unix sockets may be forbidden in a sandbox.
            return EmbeddedPostgres.builder().setPort(0)
                    .setServerConfig("unix_socket_directories", "").start();
        } catch (IOException e) {
            throw new ExceptionInInitializerError(e);
        }
    }

    @DynamicPropertySource
    static void databaseProperties(DynamicPropertyRegistry properties) {
        properties.add("spring.datasource.url", () -> POSTGRES.getJdbcUrl("postgres", "postgres"));
        properties.add("spring.datasource.username", () -> "postgres");
        properties.add("spring.datasource.password", () -> "");
    }

    public static final class PostgresCleanup extends AbstractTestExecutionListener {
        @Override public int getOrder() { return 0; }

        @Override public void afterTestClass(TestContext testContext) throws IOException {
            // After callbacks run in reverse order: @DirtiesContext's listener
            // closes the application and pool before this lowest-order cleanup.
            POSTGRES.close();
        }
    }

    @Test
    void rcsEndpointsAreAbsentFromMockInstance() throws Exception {
        var request = HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + "/v1/rcs/runtime"))
                .timeout(Duration.ofSeconds(5)).header("X-API-Key", API_KEY).GET().build();
        assertEquals(404, client.send(request, HttpResponse.BodyHandlers.ofString()).statusCode());
    }

    @Test
    void mockRuntimeKeepsPilotDisabledWithoutRequiringLiveSettings() throws Exception {
        JsonNode runtime = get("/v1/runtime");
        assertFalse(runtime.path("pilotEnabled").asBoolean());
        assertTrue(runtime.path("pilotCampaignId").isNull());
        assertTrue(runtime.path("pilotTemplateName").isNull());
        assertTrue(runtime.path("pilotTemplateLanguage").isNull());
        assertEquals(0, runtime.path("pilotMaxRequests").asInt());
        assertEquals(0, runtime.path("pilotUsedRequests").asLong());
        assertEquals(0, runtime.path("pilotAllowedRecipientsCount").asInt());
        assertFalse(runtime.toString().contains("invalid-for-live"));
    }

    @Test
    void validBatchTravelsThroughHttpDatabaseAndLocalQueueToMockDelivery() throws Exception {
        ObjectNode batch = batch();
        var recipients = batch.putArray("recipients");
        for (int i = 1; i <= 3; i++) {
            recipients.addObject().put("phone", "+1999555000" + i)
                    .put("consentReference", "synthetic-test-consent");
        }

        HttpResponse<String> response = post(batch, true);
        assertEquals(202, response.statusCode(), response.body());
        JsonNode accepted = mapper.readTree(response.body());
        assertEquals("mock", accepted.path("mode").asText());
        assertEquals(3, accepted.path("requested").asInt());
        assertEquals(3, accepted.path("messageIds").size());

        awaitDelivered(batch.path("campaignId").asText(), 3);
        for (JsonNode id : accepted.path("messageIds")) {
            JsonNode message = get("/v1/messages/" + id.asText());
            assertEquals("DELIVERED", message.path("status").asText());
            assertEquals(1, message.path("attemptCount").asInt());
        }
    }

    @Test
    void missingApiKeyRejectsBatch() throws Exception {
        ObjectNode batch = batch();
        batch.putArray("recipients").addObject().put("phone", "+19995550101")
                .put("consentReference", "synthetic-test-consent");

        HttpResponse<String> response = post(batch, false);

        assertEquals(401, response.statusCode(), response.body());
        assertNoMessages(batch.path("campaignId").asText());
    }

    @Test
    void nullRecipientElementReturnsBadRequestWithoutPersistingMessages() throws Exception {
        ObjectNode batch = batch();
        batch.putArray("recipients").addNull();

        HttpResponse<String> response = post(batch, true);

        assertEquals(400, response.statusCode(), response.body());
        assertNoMessages(batch.path("campaignId").asText());
    }

    @Test
    void nullRecipientPhoneReturnsBadRequestWithoutPersistingMessages() throws Exception {
        ObjectNode batch = batch();
        batch.putArray("recipients").addObject().putNull("phone")
                .put("consentReference", "synthetic-test-consent");

        HttpResponse<String> response = post(batch, true);

        assertEquals(400, response.statusCode(), response.body());
        assertNoMessages(batch.path("campaignId").asText());
    }

    @Test
    void idempotencyConflictReturns409AndRollsBackTheCompleteBatch() throws Exception {
        ObjectNode original = batch();
        original.putArray("recipients").addObject().put("phone", "+19995550102")
                .put("consentReference", "synthetic-test-consent");
        HttpResponse<String> first = post(original, true);
        assertEquals(202, first.statusCode(), first.body());
        JsonNode originalIds = mapper.readTree(first.body()).path("messageIds");

        ObjectNode conflicting = original.deepCopy();
        conflicting.put("expiresAt", Instant.parse(original.path("expiresAt").asText()).plusSeconds(60).toString());
        // This recipient sorts before the conflict, so its insert must be rolled back too.
        conflicting.withArray("recipients").addObject().put("phone", "+19995550101")
                .put("consentReference", "synthetic-test-consent");
        HttpResponse<String> rejected = post(conflicting, true);

        assertEquals(409, rejected.statusCode(), rejected.body());
        assertEquals("IDEMPOTENCY_CONFLICT", mapper.readTree(rejected.body()).path("error").asText());
        assertEquals(1, total(get("/v1/campaigns/" + original.path("campaignId").asText() + "/stats")));

        HttpResponse<String> replay = post(original, true);
        assertEquals(202, replay.statusCode(), replay.body());
        assertEquals(originalIds, mapper.readTree(replay.body()).path("messageIds"));
    }

    @Test
    void invalidTemplateRemains400WithoutPersistingMessages() throws Exception {
        ObjectNode invalid = batch();
        ((ObjectNode) invalid.path("template")).put("name", "Invalid template name");
        invalid.putArray("recipients").addObject().put("phone", "+19995550103")
                .put("consentReference", "synthetic-test-consent");

        HttpResponse<String> rejected = post(invalid, true);

        assertEquals(400, rejected.statusCode(), rejected.body());
        assertNotEquals("IDEMPOTENCY_CONFLICT", mapper.readTree(rejected.body()).path("error").asText());
        assertNoMessages(invalid.path("campaignId").asText());
    }

    private ObjectNode batch() {
        ObjectNode body = mapper.createObjectNode();
        body.put("campaignId", "http-test-" + UUID.randomUUID());
        body.put("expiresAt", Instant.now().plusSeconds(3600).toString());
        ObjectNode template = body.putObject("template");
        template.put("name", "integration_test");
        template.putObject("language").put("code", "en_US");
        return body;
    }

    private HttpResponse<String> post(JsonNode body, boolean authenticated) throws Exception {
        HttpRequest.Builder request = request("/v1/messages")
                .header("Content-Type", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(mapper.writeValueAsString(body)));
        if (authenticated) request.header("X-API-Key", API_KEY);
        return client.send(request.build(), HttpResponse.BodyHandlers.ofString());
    }

    private JsonNode get(String path) throws Exception {
        HttpResponse<String> response = client.send(request(path).header("X-API-Key", API_KEY)
                .GET().build(), HttpResponse.BodyHandlers.ofString());
        assertEquals(200, response.statusCode(), response.body());
        return mapper.readTree(response.body());
    }

    private HttpRequest.Builder request(String path) {
        return HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
                .timeout(Duration.ofSeconds(2));
    }

    private void awaitDelivered(String campaignId, long expected) throws Exception {
        long deadline = System.nanoTime() + Duration.ofSeconds(20).toNanos();
        JsonNode stats = null;
        while (System.nanoTime() < deadline) {
            stats = get("/v1/campaigns/" + campaignId + "/stats");
            if (stats.path("DELIVERED").asLong() == expected) {
                assertEquals(expected, total(stats), stats.toString());
                return;
            }
            Thread.sleep(100);
        }
        fail("Mock delivery did not finish within 20 seconds; latest stats: " + stats);
    }

    private void assertNoMessages(String campaignId) throws Exception {
        assertEquals(0, total(get("/v1/campaigns/" + campaignId + "/stats")));
    }

    private long total(JsonNode stats) {
        long total = 0;
        for (JsonNode value : stats) total += value.asLong();
        return total;
    }
}
