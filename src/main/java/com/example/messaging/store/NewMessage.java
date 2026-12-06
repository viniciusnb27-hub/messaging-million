package com.example.messaging.store;

import java.time.Instant;

/** senderId is optional: null keeps the single default sender of earlier versions. */
public record NewMessage(String campaignId, String recipient, String templateJson,
                         String consentReference, Instant expiresAt, String senderId) {
    public NewMessage(String campaignId, String recipient, String templateJson,
                      String consentReference, Instant expiresAt) {
        this(campaignId, recipient, templateJson, consentReference, expiresAt, null);
    }
}
