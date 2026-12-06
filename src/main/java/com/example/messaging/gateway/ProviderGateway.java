package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import java.util.UUID;

/** One submission attempt. Implementations must not retry an ambiguous POST. */
public interface ProviderGateway {
    SendResult send(UUID messageId, String recipient, JsonNode template);

    /**
     * Sends through a specific sender (Meta phone_number_id). A null senderId means the
     * gateway's default sender. Gateways without sender routing ignore it.
     */
    default SendResult send(UUID messageId, String recipient, JsonNode template, String senderId) {
        return send(messageId, recipient, template);
    }
}
