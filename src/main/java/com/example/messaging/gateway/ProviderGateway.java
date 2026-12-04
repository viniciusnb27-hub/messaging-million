package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import java.util.UUID;

/** One submission attempt. Implementations must not retry an ambiguous POST. */
public interface ProviderGateway {
    SendResult send(UUID messageId, String recipient, JsonNode template);
}
