package com.example.messaging.rcs;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

class RcsConfigurationTest {
    @Test void malformedUnicodeCannotEnterThePilot() {
        assertFalse(RcsPilot.validBody("Invalid \uD800"));
        assertFalse(RcsPilot.validBody("Invalid \uDC00"));
        assertTrue(RcsPilot.validBody("Valid \uD83D\uDE00"));
    }
    @Test void liveSendingRequiresExplicitEnablementStrongKeyAndSqs() {
        assertThrows(IllegalArgumentException.class, () -> gateway(new MockEnvironment()));
        var enabled = new MockEnvironment().withProperty("messaging.live-enabled", "true")
                .withProperty("messaging.api-key", "short");
        assertThrows(IllegalArgumentException.class, () -> gateway(enabled));
        enabled.withProperty("messaging.api-key", "synthetic-key-longer-than-thirty-two-characters")
                .withProperty("messaging.queue-mode", "local");
        assertThrows(IllegalArgumentException.class, () -> gateway(enabled));
    }
    @ParameterizedTest
    @ValueSource(strings = {"http://example.test/webhooks/twilio/rcs", "https://example.test/wrong",
            "https://example.test/webhooks/twilio/rcs?messageId=abc", "https://example.test/webhooks/twilio/rcs#fragment",
            "https://user:secret@example.test/webhooks/twilio/rcs", "not a URI"})
    void callbackConfigurationRejectsUnstableOrInsecureSignedUrls(String url) {
        var exception = assertThrows(IllegalArgumentException.class, () -> RcsConfiguration.callbackBase(
                new MockEnvironment().withProperty("messaging.rcs.status-callback-url", url)));
        assertFalse(exception.getMessage().contains("secret"));
    }
    private void gateway(MockEnvironment environment) {
        new RcsConfiguration().rcsGateway(environment, new ObjectMapper(), null, null);
    }
}
