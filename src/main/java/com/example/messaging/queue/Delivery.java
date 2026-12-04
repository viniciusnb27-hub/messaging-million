package com.example.messaging.queue;

import java.util.Objects;
import java.util.UUID;

/** A receipt identifies this delivery attempt, not the logical message. */
public record Delivery(UUID messageId, String receipt) {
    public Delivery {
        Objects.requireNonNull(messageId, "messageId");
        if (receipt == null || receipt.isBlank()) {
            throw new IllegalArgumentException("receipt must not be blank");
        }
    }
}
