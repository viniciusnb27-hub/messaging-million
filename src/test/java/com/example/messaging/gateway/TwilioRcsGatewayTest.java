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
import java.time.ZoneOffset;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.util.Base64;
import java.util.Map;
import java.util.Set;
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
import org.junit.jupiter.params.provider.ValueSource;

class TwilioRcsGatewayTest {
    private static final String ACCOUNT = "AC" + "a".repeat(32);
    private static final String SID = "SM" + "1".repeat(32);
    private static final String SENDER = "rcs:brand_xyz123_agent";
    private static final URI CALLBACK = URI.create("https://callbacks.example.com/webhooks/twilio/rcs");
    private final ObjectMapper mapper = new ObjectMapper();
    private final UUID messageId = UUID.fromString("177d406c-0f16-43e0-a302-5bb87f9a41c1");
    private final AtomicInteger received = new AtomicInteger();
    private final AtomicReference<Map<String, String>> capturedForm = new AtomicReference<>();
    private final AtomicReference<String> capturedPath = new AtomicReference<>();
    private final AtomicReference<String> capturedAuthorization = new AtomicReference<>();
    private final AtomicReference<String> capturedContentType = new AtomicReference<>();
    private final CountDownLatch responseRelease = new CountDownLatch(1);
    private HttpServer server;
    private URI base;
    private volatile int responseStatus = 201;
    private volatile String responseBody = "{\"sid\":\"" + SID + "\",\"status\":\"queued\",\"error_code\":null}";
    private volatile String retryAfter;
    private volatile boolean holdResponse;

    @BeforeEach
    void startLocalServer() throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", 0), 0);
        server.createContext("/", exchange -> {
            received.incrementAndGet();
            capturedPath.set(exchange.getRequestURI().getPath());
            capturedAuthorization.set(exchange.getRequestHeaders().getFirst("Authorization"));
            capturedContentType.set(exchange.getRequestHeaders().getFirst("Content-Type"));
            capturedForm.set(TwilioRcsWebhookSupport.parseForm(exchange.getRequestBody().readAllBytes()));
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
                byte[] bytes = responseBody.getBytes(StandardCharsets.UTF_8);
                exchange.getResponseHeaders().set("Content-Type", "application/json");
                exchange.sendResponseHeaders(responseStatus, responseStatus == 204 ? -1 : bytes.length);
                if (responseStatus != 204) {
                    exchange.getResponseBody().write(bytes);
                }
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
            } catch (IOException clientTimedOut) {
                // The timeout test intentionally closes before the local server responds.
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
    void postsRcsOnlyUtf8BodyWithExactCallbackAndNoFallbackOnce() {
        String body = "Olá João! Ação + 2 & link=https://example.com/?a=1&b=2 🚀";
        SendResult result = gateway(Duration.ofSeconds(2)).send(messageId, "+5511999999999", template(body));
        assertEquals(Outcome.ACCEPTED, result.outcome());
        assertEquals(SID, result.providerId());
        assertEquals(1, received.get());
        assertEquals("/2010-04-01/Accounts/" + ACCOUNT + "/Messages.json", capturedPath.get());
        assertEquals("Basic " + Base64.getEncoder().encodeToString(
                (ACCOUNT + ":local-fake-token").getBytes(StandardCharsets.UTF_8)), capturedAuthorization.get());
        assertTrue(capturedContentType.get().startsWith("application/x-www-form-urlencoded"));
        assertEquals(Set.of("From", "To", "Body", "StatusCallback"), capturedForm.get().keySet());
        assertEquals(SENDER, capturedForm.get().get("From"));
        assertEquals("rcs:+5511999999999", capturedForm.get().get("To"));
        assertEquals(body, capturedForm.get().get("Body"));
        assertEquals(CALLBACK + "?messageId=" + messageId, capturedForm.get().get("StatusCallback"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"SM", "MM"})
    void acceptsDocumentedMessageSidPrefixes(String prefix) {
        responseBody = "{\"sid\":\"" + prefix + "2".repeat(32) + "\"}";
        assertEquals(Outcome.ACCEPTED, send().outcome());
        assertEquals(1, received.get());
    }

    @ParameterizedTest
    @CsvSource({"400,21614,PERMANENT", "401,20003,PERMANENT", "403,20403,PERMANENT",
            "408,30000,UNKNOWN", "429,20429,RETRYABLE", "500,30000,UNKNOWN",
            "502,30000,UNKNOWN", "503,30000,UNKNOWN"})
    void separatesExplicitRejectionFromAmbiguousFailure(int status, String code, Outcome expected) {
        responseStatus = status;
        responseBody = "{\"code\":" + code + ",\"message\":\"do not persist this provider message\"}";
        SendResult result = send();
        assertEquals(expected, result.outcome());
        assertEquals("TWILIO_" + code, result.errorCode());
        assertEquals(1, received.get());
    }

    @Test
    void sanitizedErrorCodeCannotPersistProviderContent() {
        responseStatus = 400;
        responseBody = "{\"code\":\"token=private&recipient=private\"}";
        assertEquals("TWILIO_HTTP_400", send().errorCode());
    }

    @Test
    void throttlingHonorsRetryAfterWithoutRetrying() {
        responseStatus = 429;
        responseBody = "{\"code\":20429}";
        retryAfter = "37";
        SendResult result = send();
        assertEquals(Outcome.RETRYABLE, result.outcome());
        assertEquals(Duration.ofSeconds(37), result.retryAfter());
        assertEquals(1, received.get());
    }

    @Test
    void throttlingHonorsHttpDateRetryAfter() {
        responseStatus = 429;
        retryAfter = ZonedDateTime.now(ZoneOffset.UTC).plusMinutes(2)
                .format(DateTimeFormatter.RFC_1123_DATE_TIME);
        Duration delay = send().retryAfter();
        assertNotNull(delay);
        assertTrue(delay.toSeconds() >= 115 && delay.toSeconds() <= 120);
    }

    @ParameterizedTest
    @ValueSource(strings = {"-1", "invalid", "99999999999999999999999999"})
    void invalidRetryAfterDoesNotInventDelay(String value) {
        responseStatus = 429;
        retryAfter = value;
        assertNull(send().retryAfter());
    }

    @ParameterizedTest
    @ValueSource(strings = {"{}", "truncated {", "[]", "null", "{\"sid\":\"SMshort\"}",
            "{\"sid\":\"wamid.unrelated\"}", "{\"sid\":123}"})
    void malformedAcceptanceIsUnknown(String body) {
        responseBody = body;
        assertEquals(Outcome.UNKNOWN, send().outcome());
        assertEquals(1, received.get());
    }

    @Test
    void validSidWithProviderErrorIsNotAnAcceptance() {
        responseBody = "{\"sid\":\"" + SID + "\",\"error_code\":30001}";
        assertEquals(Outcome.UNKNOWN, send().outcome());
    }

    @Test
    void emptySuccessIsUnknown() {
        responseStatus = 204;
        responseBody = "";
        assertEquals(Outcome.UNKNOWN, send().outcome());
    }

    @Test
    void timeoutAfterPostIsUnknownAndNeverRetried() {
        holdResponse = true;
        SendResult result = gateway(Duration.ofSeconds(1)).send(messageId, "+5511999999999", template("Olá"));
        assertEquals(Outcome.UNKNOWN, result.outcome());
        assertEquals("TWILIO_TRANSPORT_TIMEOUT", result.errorCode());
        assertEquals(1, received.get());
    }

    @Test
    void disconnectedLocalTransportIsUnknown() {
        server.stop(0);
        SendResult result = send();
        assertEquals(Outcome.UNKNOWN, result.outcome());
        assertEquals("TWILIO_TRANSPORT_IO", result.errorCode());
        assertEquals(0, received.get());
    }

    @Test
    void neverFollowsRedirectWithCredentials() {
        responseStatus = 307;
        assertEquals(Outcome.UNKNOWN, send().outcome());
        assertEquals(1, received.get());
    }

    @ParameterizedTest
    @ValueSource(strings = {"{}", "{\"name\":\"meta_template\",\"language\":{\"code\":\"pt_BR\"}}",
            "{\"channel\":\"whatsapp\",\"body\":\"text\"}", "{\"channel\":\"RCS\",\"body\":\"text\"}",
            "{\"channel\":\"rcs\",\"body\":123}", "{\"channel\":\"rcs\",\"body\":\" \"}",
            "{\"channel\":\"rcs\",\"body\":\"text\",\"MessagingServiceSid\":\"MGother\"}"})
    void rejectsMalformedOrCrossChannelPayloadBeforeHttp(String body) throws IOException {
        assertEquals(Outcome.PERMANENT, gateway(Duration.ofSeconds(2))
                .send(messageId, "+5511999999999", mapper.readTree(body)).outcome());
        assertEquals(0, received.get());
    }

    @Test
    void enforcesBodyLengthUnicodeAndE164BeforeHttp() {
        TwilioRcsGateway gateway = gateway(Duration.ofSeconds(2));
        for (String body : new String[]{"a".repeat(1601), "\uD800"}) {
            assertEquals(Outcome.PERMANENT, gateway.send(messageId, "+5511999999999", template(body)).outcome());
        }
        assertEquals(Outcome.PERMANENT, gateway.send(messageId, "5511999999999", template("Olá")).outcome());
        assertEquals(Outcome.PERMANENT, gateway.send(null, "+5511999999999", template("Olá")).outcome());
        assertEquals(0, received.get());
        assertEquals(Outcome.ACCEPTED, gateway.send(messageId, "+5511999999999", template("a".repeat(1600))).outcome());
    }

    @Test
    void productionConstructorNeverPermitsOtherHostsOrCleartext() {
        for (String origin : new String[]{"http://api.twilio.com", "https://evil.example",
                "https://api.twilio.com.evil.example", "https://user@api.twilio.com",
                "https://api.twilio.com/path", "https://api.twilio.com:444", "http://127.0.0.1:8080",
                "https://api.twilio.com?query=1", "https://api.twilio.com#fragment"}) {
            assertThrows(IllegalArgumentException.class, () -> production(URI.create(origin), CALLBACK, SENDER));
        }
        assertDoesNotThrow(() -> production(URI.create("https://api.twilio.com"), CALLBACK, SENDER));
        assertEquals(0, received.get());
    }

    @Test
    void requiresAnRcsSenderAndExactHttpsCallbackPath() {
        for (String sender : new String[]{"", "+15551234567", "whatsapp:+15551234567", "rcs:", "rcs:id\r\n"}) {
            assertThrows(IllegalArgumentException.class,
                    () -> production(URI.create("https://api.twilio.com"), CALLBACK, sender));
        }
        for (String callback : new String[]{"http://example.com/webhooks/twilio/rcs",
                "https://example.com/wrong", "https://example.com/webhooks/twilio/rcs?extra=1",
                "https://example.com/webhooks/twilio/rcs#fragment", "https://user@example.com/webhooks/twilio/rcs"}) {
            assertThrows(IllegalArgumentException.class,
                    () -> production(URI.create("https://api.twilio.com"), URI.create(callback), SENDER));
        }
    }

    private SendResult send() {
        return gateway(Duration.ofSeconds(2)).send(messageId, "+5511999999999", template("Olá"));
    }

    private TwilioRcsGateway gateway(Duration timeout) {
        return TwilioRcsGateway.localTestGateway(mapper, base, ACCOUNT, "local-fake-token", SENDER, CALLBACK, timeout);
    }

    private TwilioRcsGateway production(URI origin, URI callback, String sender) {
        return new TwilioRcsGateway(mapper, origin, ACCOUNT, "local-fake-token", sender, callback, Duration.ofSeconds(1));
    }

    private JsonNode template(String body) {
        return mapper.createObjectNode().put("channel", "rcs").put("body", body);
    }
}
