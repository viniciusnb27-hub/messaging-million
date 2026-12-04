package com.example.messaging.gateway;

import static org.junit.jupiter.api.Assertions.*;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetSocketAddress;
import java.net.URI;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.UUID;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;

class MetaGatewayTest {
    private final ObjectMapper mapper = new ObjectMapper();
    private final UUID messageId = UUID.fromString("177d406c-0f16-43e0-a302-5bb87f9a41c1");
    private final AtomicInteger received = new AtomicInteger();
    private final AtomicReference<JsonNode> capturedBody = new AtomicReference<>();
    private final AtomicReference<String> capturedPath = new AtomicReference<>();
    private final AtomicReference<String> capturedAuthorization = new AtomicReference<>();
    private final CountDownLatch responseRelease = new CountDownLatch(1);
    private HttpServer server;
    private URI base;
    private volatile int responseStatus = 200;
    private volatile String responseBody = "{\"messages\":[{\"id\":\"wamid.test-123\"}]}";
    private volatile String retryAfter;
    private volatile boolean holdResponse;

    @BeforeEach
    void startLocalServer() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> {
            received.incrementAndGet();
            capturedPath.set(exchange.getRequestURI().getPath());
            capturedAuthorization.set(exchange.getRequestHeaders().getFirst("Authorization"));
            capturedBody.set(mapper.readTree(exchange.getRequestBody()));
            try {
                if (holdResponse) {
                    responseRelease.await(3, TimeUnit.SECONDS);
                }
                if (retryAfter != null) {
                    exchange.getResponseHeaders().set("Retry-After", retryAfter);
                }
                if (responseStatus == 307) {
                    exchange.getResponseHeaders().set("Location", base + "/redirect-target");
                }
                byte[] data = responseBody.getBytes(StandardCharsets.UTF_8);
                exchange.getResponseHeaders().set("Content-Type", "application/json");
                exchange.sendResponseHeaders(responseStatus, responseStatus == 204 ? -1 : data.length);
                if (responseStatus != 204) {
                    exchange.getResponseBody().write(data);
                }
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            } catch (IOException clientTimedOut) {
                // Deliberately possible in timeout/disconnected-response tests.
            } finally {
                exchange.close();
            }
        });
        server.start();
        base = URI.create("http://127.0.0.1:" + server.getAddress().getPort());
    }

    @AfterEach
    void stopLocalServer() {
        responseRelease.countDown();
        server.stop(0);
    }

    @Test
    void sendsMarketingTemplateAndInternalCorrelationExactlyOnce() throws Exception {
        JsonNode template = template();
        SendResult result = gateway("/marketing_messages", Duration.ofSeconds(2))
                .send(messageId, "+5511999999999", template);

        assertEquals(Outcome.ACCEPTED, result.outcome());
        assertEquals("wamid.test-123", result.providerId());
        assertEquals(1, received.get());
        assertEquals("/v99.0/123456/marketing_messages", capturedPath.get());
        assertEquals("Bearer local-fake-token", capturedAuthorization.get());
        assertEquals("whatsapp", capturedBody.get().path("messaging_product").asText());
        assertEquals("individual", capturedBody.get().path("recipient_type").asText());
        assertEquals("5511999999999", capturedBody.get().path("to").asText());
        assertEquals("template", capturedBody.get().path("type").asText());
        assertEquals(template, capturedBody.get().path("template"));
        assertEquals(messageId.toString(), capturedBody.get().path("biz_opaque_callback_data").asText());
    }

    @Test
    void supportsExplicitCloudMessagesRoute() throws Exception {
        gateway("/messages", Duration.ofSeconds(2)).send(messageId, "+5511999999999", template());
        assertEquals("/v99.0/123456/messages", capturedPath.get());
    }

    @Test
    void throttlingReturnsRetryAfterWithoutRetryingHttp() throws Exception {
        responseStatus = 429;
        responseBody = "{\"error\":{\"code\":130429}}";
        retryAfter = "37";
        SendResult result = send();
        assertEquals(Outcome.RETRYABLE, result.outcome());
        assertEquals("130429", result.errorCode());
        assertEquals(Duration.ofSeconds(37), result.retryAfter());
        assertEquals(1, received.get());
    }

    @Test
    void honorsHttpDateRetryAfter() throws Exception {
        responseStatus = 429;
        retryAfter = ZonedDateTime.now(java.time.ZoneOffset.UTC).plusMinutes(2)
                .format(DateTimeFormatter.RFC_1123_DATE_TIME);
        SendResult result = send();
        assertEquals(Outcome.RETRYABLE, result.outcome());
        assertNotNull(result.retryAfter());
        assertTrue(result.retryAfter().toSeconds() >= 115);
        assertTrue(result.retryAfter().toSeconds() <= 120);
    }

    @ParameterizedTest
    @CsvSource({"400,131056,RETRYABLE", "400,130429,RETRYABLE", "400,131049,PERMANENT",
            "401,190,PERMANENT", "403,10,PERMANENT", "408,131000,UNKNOWN", "500,131000,UNKNOWN",
            "502,1,UNKNOWN", "503,2,UNKNOWN"})
    void classifiesExplicitRejectionSeparatelyFromAmbiguousServerFailure(
            int status, String errorCode, Outcome expected) throws Exception {
        responseStatus = status;
        responseBody = "{\"error\":{\"code\":" + errorCode + "}}";
        SendResult result = send();
        assertEquals(expected, result.outcome());
        assertEquals(errorCode, result.errorCode());
        assertEquals(1, received.get());
    }

    @Test
    void explicitTransientRejectionIsRetryable() throws Exception {
        responseStatus = 400;
        responseBody = "{\"error\":{\"code\":131057,\"is_transient\":true}}";
        assertEquals(Outcome.RETRYABLE, send().outcome());
    }

    @Test
    void serverFailureStaysUnknownEvenWhenProviderSaysTransient() throws Exception {
        responseStatus = 503;
        responseBody = "{\"error\":{\"code\":2,\"is_transient\":true}}";
        assertEquals(Outcome.UNKNOWN, send().outcome());
        assertEquals(1, received.get());
    }

    @Test
    void successWithoutMessageIdIsUnknown() throws Exception {
        responseBody = "{}";
        assertEquals(Outcome.UNKNOWN, send().outcome());
    }

    @Test
    void malformedSuccessfulResponseIsUnknown() throws Exception {
        responseBody = "upstream returned truncated JSON {";
        assertEquals(Outcome.UNKNOWN, send().outcome());
    }

    @Test
    void emptySuccessfulResponseIsUnknown() throws Exception {
        responseStatus = 204;
        responseBody = "";
        assertEquals(Outcome.UNKNOWN, send().outcome());
    }

    @Test
    void timeoutAfterServerReceivesPostIsUnknownAndNeverRetried() throws Exception {
        holdResponse = true;
        SendResult result = gateway("/marketing_messages", Duration.ofSeconds(1))
                .send(messageId, "+5511999999999", template());
        assertEquals(Outcome.UNKNOWN, result.outcome());
        assertEquals("TRANSPORT_TIMEOUT", result.errorCode());
        assertEquals(1, received.get());
    }

    @Test
    void refusesToFollowRedirectsWithCredentials() throws Exception {
        responseStatus = 307;
        assertEquals(Outcome.UNKNOWN, send().outcome());
        assertEquals(1, received.get());
    }

    @Test
    void invalidRequestNeverReachesTransport() throws Exception {
        assertEquals(Outcome.PERMANENT,
                gateway("/marketing_messages", Duration.ofSeconds(2))
                        .send(messageId, "11999999999", template()).outcome());
        assertEquals(0, received.get());
    }

    @Test
    void productionConstructorRequiresMetaHttpsOriginAndExplicitVersion() {
        for (String origin : new String[]{"http://graph.facebook.com", "https://evil.example",
                "https://graph.facebook.com.evil.example", "https://user@graph.facebook.com",
                "https://graph.facebook.com/path", "https://graph.facebook.com:444", "http://127.0.0.1:8080"}) {
            assertThrows(IllegalArgumentException.class, () -> new MetaGateway(mapper, URI.create(origin),
                    "v99.0", "123456", "fake", "/marketing_messages", Duration.ofSeconds(1)));
        }
        assertThrows(IllegalArgumentException.class, () -> new MetaGateway(mapper,
                URI.create("https://graph.facebook.com"), null, "123456", "fake",
                "/marketing_messages", Duration.ofSeconds(1)));
    }

    @Test
    void mockIsDeterministicAndOffline() throws Exception {
        MockGateway mock = new MockGateway();
        SendResult first = mock.send(messageId, "+5511999999999", template());
        SendResult second = mock.send(messageId, "+5511999999999", template());
        assertEquals(first, second);
        assertEquals(Outcome.ACCEPTED, first.outcome());
        assertEquals("mock-" + messageId, first.providerId());
        assertEquals(0, received.get());
    }

    private SendResult send() throws Exception {
        return gateway("/marketing_messages", Duration.ofSeconds(2))
                .send(messageId, "+5511999999999", template());
    }

    private MetaGateway gateway(String path, Duration timeout) {
        return MetaGateway.localTestGateway(mapper, base, "v99.0", "123456",
                "local-fake-token", path, timeout);
    }

    private JsonNode template() throws Exception {
        return mapper.readTree("""
                {"name":"approved_marketing_template","language":{"code":"pt_BR"},
                 "components":[{"type":"body","parameters":[{"type":"text","text":"Vinícius"}]}]}
                """);
    }
}
