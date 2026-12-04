package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import java.util.Objects;
import java.util.UUID;

/** Offline, deterministic acceptance only. No network connection or delivery is simulated. */
public final class MockGateway implements ProviderGateway {
    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template) {
        Objects.requireNonNull(messageId, "messageId");
        return new SendResult(Outcome.ACCEPTED, "mock-" + messageId, null, null);
    }
}
