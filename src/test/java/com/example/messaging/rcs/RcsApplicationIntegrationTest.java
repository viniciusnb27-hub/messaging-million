package com.example.messaging.rcs;

import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.queue.MessageQueue;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.ApplicationContext;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.*;
import org.springframework.test.context.bean.override.mockito.MockitoBean;
import org.springframework.test.context.support.AbstractTestExecutionListener;

import java.io.IOException;
import java.net.URI;
import java.net.http.*;
import java.time.Duration;
import java.time.Instant;

import static org.junit.jupiter.api.Assertions.*;
import static org.mockito.Mockito.verifyNoInteractions;

@SpringBootTest(webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT, properties = {
        "server.address=127.0.0.1", "messaging.mode=twilio-rcs", "messaging.live-enabled=true",
        "messaging.queue-mode=sqs", "messaging.workers-enabled=false", "messaging.rate=1", "messaging.workers=1",
        "messaging.api-key=rcs-integration-test-key-at-least-32-characters",
        "messaging.rcs.account-sid=AC11111111111111111111111111111111",
        "messaging.rcs.auth-token=synthetic-token-not-a-real-credential",
        "messaging.rcs.sender=rcs:brand_test_agent",
        "messaging.rcs.status-callback-url=https://callback.example.test/webhooks/twilio/rcs",
        "messaging.rcs.request-timeout-seconds=15", "messaging.rcs.pilot.enabled=true",
        "messaging.rcs.pilot.campaign-id=rcs-boot-test", "messaging.rcs.pilot.recipients=+12025550101",
        "messaging.rcs.pilot.body=Authorized test", "messaging.rcs.pilot.max-requests=2",
        "spring.flyway.enabled=true"
})
@DirtiesContext(classMode = DirtiesContext.ClassMode.AFTER_CLASS)
@TestExecutionListeners(listeners = RcsApplicationIntegrationTest.PostgresCleanup.class,
        mergeMode = TestExecutionListeners.MergeMode.MERGE_WITH_DEFAULTS)
class RcsApplicationIntegrationTest {
    private static final String KEY = "rcs-integration-test-key-at-least-32-characters";
    private static final EmbeddedPostgres POSTGRES = startPostgres();
    @MockitoBean private MessageQueue queue;
    @Autowired private ApplicationContext context;
    @Autowired private ObjectMapper mapper;
    @LocalServerPort private int port;
    private final HttpClient client = HttpClient.newBuilder().connectTimeout(Duration.ofSeconds(3)).build();

    static EmbeddedPostgres startPostgres() {
        try { return EmbeddedPostgres.builder().setPort(0).setServerConfig("unix_socket_directories", "").start(); }
        catch (IOException failure) { throw new ExceptionInInitializerError(failure); }
    }
    @DynamicPropertySource static void database(DynamicPropertyRegistry properties) {
        properties.add("spring.datasource.url", () -> POSTGRES.getJdbcUrl("postgres", "postgres"));
        properties.add("spring.datasource.username", () -> "postgres");
        properties.add("spring.datasource.password", () -> "");
    }
    public static final class PostgresCleanup extends AbstractTestExecutionListener {
        @Override public int getOrder() { return 0; }
        @Override public void afterTestClass(TestContext ignored) throws IOException { POSTGRES.close(); }
    }
    @Test void startsWithOnlyRcsGatewayAndPersistsRcsRequestsWithoutSending() throws Exception {
        var gateways = context.getBeansOfType(ProviderGateway.class);
        assertEquals(1, gateways.size());
        assertInstanceOf(GuardedRcsGateway.class, gateways.values().iterator().next());
        var runtime = request("/v1/rcs/runtime", null);
        assertEquals(200, runtime.statusCode());
        var data = mapper.readTree(runtime.body());
        assertEquals("twilio-rcs", data.path("mode").asText());
        assertEquals(2, data.path("pilotMaxRequests").asInt());
        assertFalse(data.path("smsFallbackEnabled").asBoolean());
        assertFalse(runtime.body().contains("synthetic-token"));

        var batch = mapper.createObjectNode().put("campaignId", "rcs-boot-test")
                .put("body", "Authorized test").put("expiresAt", Instant.now().plusSeconds(3600).toString());
        batch.putArray("recipients").addObject().put("phone", "+12025550101").put("consentReference", "synthetic");
        var response = request("/v1/rcs/messages", batch.toString());
        assertEquals(202, response.statusCode(), response.body());
        String id = mapper.readTree(response.body()).path("messageIds").get(0).asText();
        var message = request("/v1/messages/" + id, null);
        assertEquals("PENDING", mapper.readTree(message.body()).path("status").asText());
        assertEquals(0, mapper.readTree(request("/v1/rcs/runtime", null).body()).path("pilotUsedRequests").asInt());
        verifyNoInteractions(queue);
    }
    @Test void rejectsLegacyWhatsappRouteInRcsInstance() throws Exception {
        var batch = mapper.createObjectNode().put("campaignId", "legacy")
                .put("expiresAt", Instant.now().plusSeconds(3600).toString());
        batch.putObject("template").put("name", "demo").putObject("language").put("code", "pt_BR");
        batch.putArray("recipients").addObject().put("phone", "+12025550101").put("consentReference", "synthetic");
        assertEquals(409, request("/v1/messages", batch.toString()).statusCode());
        assertEquals(404, request("/webhooks/whatsapp", "{}").statusCode());
    }
    private HttpResponse<String> request(String path, String body) throws Exception {
        var builder = HttpRequest.newBuilder(URI.create("http://127.0.0.1:" + port + path))
                .timeout(Duration.ofSeconds(10)).header("X-API-Key", KEY);
        if (body != null) builder.header("Content-Type", "application/json").POST(HttpRequest.BodyPublishers.ofString(body));
        return client.send(builder.build(), HttpResponse.BodyHandlers.ofString());
    }
}
