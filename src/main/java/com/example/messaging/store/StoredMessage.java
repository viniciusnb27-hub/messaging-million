package com.example.messaging.store;

import java.time.Instant;
import java.util.UUID;

public record StoredMessage(UUID id, String campaignId, String recipient, String templateJson,
                            String status, String providerId, int attemptCount,
                            Instant expiresAt, UUID leaseToken) {
}
