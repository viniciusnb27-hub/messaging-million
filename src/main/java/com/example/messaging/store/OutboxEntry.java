package com.example.messaging.store;

import java.util.UUID;

public record OutboxEntry(UUID id, UUID messageId, UUID leaseToken) {
}
