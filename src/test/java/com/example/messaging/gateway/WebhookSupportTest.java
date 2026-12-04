package com.example.messaging.gateway;

import static org.junit.jupiter.api.Assertions.*;

import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;

class WebhookSupportTest {
    private static final String GOLDEN_SIGNATURE =
            "sha256=f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8";
    private static final byte[] GOLDEN_BODY = bytes("The quick brown fox jumps over the lazy dog");

    @Test
    void verifiesKnownHmacSha256VectorAndRejectsDifferentRawBytes() {
        assertTrue(WebhookSupport.verify(GOLDEN_BODY, GOLDEN_SIGNATURE, "key"));
        assertFalse(WebhookSupport.verify(bytes("The quick brown fox jumps over the lazy dog\n"),
                GOLDEN_SIGNATURE, "key"));
        assertFalse(WebhookSupport.verify(GOLDEN_BODY, GOLDEN_SIGNATURE, "other-key"));
        assertFalse(WebhookSupport.verify(GOLDEN_BODY, GOLDEN_SIGNATURE.replace("f7", "f6"), "key"));
    }

    @Test
    void rejectsMissingMalformedOrWrongAlgorithmSignatures() {
        for (String signature : new String[]{null, "", "sha1=abc", "sha256=00",
                "sha256=" + "g".repeat(64), "sha256=" + "0".repeat(66)}) {
            assertFalse(WebhookSupport.verify(GOLDEN_BODY, signature, "key"));
        }
        assertFalse(WebhookSupport.verify(GOLDEN_BODY, GOLDEN_SIGNATURE, ""));
        assertFalse(WebhookSupport.verify(null, GOLDEN_SIGNATURE, "key"));
    }

    @Test
    void parsesProviderAndInternalIdsWithProviderTimestamp() {
        UUID internalId = UUID.fromString("177d406c-0f16-43e0-a302-5bb87f9a41c1");
        List<WebhookEvent> events = WebhookSupport.parse(envelope("""
                {"id":"wamid.1","status":"delivered","timestamp":"1794240000",
                 "biz_opaque_callback_data":"%s"},
                {"id":"wamid.2","status":"failed","timestamp":"1794240001",
                 "errors":[{"code":131049,"title":"Not delivered"}]}
                """.formatted(internalId)));
        assertEquals(2, events.size());
        assertEquals(new WebhookEvent(internalId, "wamid.1", "DELIVERED", null,
                Instant.ofEpochSecond(1794240000)), events.get(0));
        assertEquals(new WebhookEvent(null, "wamid.2", "FAILED", "131049",
                Instant.ofEpochSecond(1794240001)), events.get(1));
    }

    @Test
    void unrecognizedCallbackStillAllowsProviderIdCorrelation() {
        List<WebhookEvent> events = WebhookSupport.parse(envelope("""
                {"id":"wamid.1","status":"read","timestamp":1794240000,
                 "biz_opaque_callback_data":"external-campaign-reference"}
                """));
        assertEquals(1, events.size());
        assertNull(events.getFirst().messageId());
        assertEquals("wamid.1", events.getFirst().providerId());
        assertEquals("READ", events.getFirst().status());
    }

    @Test
    void malformedStatusDoesNotInventTimestampsOrBlockOtherEvents() {
        List<WebhookEvent> events = WebhookSupport.parse(envelope("""
                {"id":"wamid.no-time","status":"delivered"},
                {"id":"wamid.bad-time","status":"sent","timestamp":"bad"},
                {"id":"wamid.negative","status":"sent","timestamp":-1},
                {"id":"wamid.overflow","status":"read","timestamp":"9223372036854775807"},
                {"status":"read","timestamp":"1794240000"},
                {"id":"wamid.future-kind","status":"other","timestamp":"1794240000"},
                {"id":"wamid.good","status":"sent","timestamp":"1794240000"}
                """));
        assertEquals(1, events.size());
        assertEquals("wamid.good", events.getFirst().providerId());
    }

    @Test
    void ignoresIncomingMessagesAndOtherWebhookObjects() {
        assertTrue(WebhookSupport.parse(bytes("""
                {"object":"whatsapp_business_account","entry":[{"changes":[
                  {"field":"messages","value":{"messages":[{"id":"incoming.1"}]}}
                ]}]}
                """)).isEmpty());
        assertTrue(WebhookSupport.parse(bytes("{\"object\":\"page\"}")).isEmpty());
        assertTrue(WebhookSupport.parse(bytes("{}")).isEmpty());
    }

    @Test
    void rejectsMalformedJson() {
        assertThrows(IllegalArgumentException.class, () -> WebhookSupport.parse(bytes("{broken")));
    }

    private static byte[] envelope(String statuses) {
        return bytes("""
                {"object":"whatsapp_business_account","entry":[{"id":"waba.1","changes":[
                  {"field":"messages","value":{"messaging_product":"whatsapp","statuses":[%s]}}
                ]}]}
                """.formatted(statuses));
    }

    private static byte[] bytes(String text) {
        return text.getBytes(StandardCharsets.UTF_8);
    }
}
