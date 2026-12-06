package com.example.messaging.store;

import java.time.Instant;
import java.util.UUID;

/** senderId is the Meta phone_number_id chosen at enqueue time; null means the default sender. */
public record StoredMessage(UUID id, String campaignId, String recipient, String templateJson,
                            String status, String providerId, int attemptCount,
                            Instant expiresAt, UUID leaseToken, String senderId) {
}
