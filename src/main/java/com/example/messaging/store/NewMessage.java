package com.example.messaging.store;

import java.time.Instant;

public record NewMessage(String campaignId, String recipient, String templateJson,
                         String consentReference, Instant expiresAt) {
}
