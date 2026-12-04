package com.example.messaging.gateway;

import java.time.Instant;
import java.util.UUID;

/** The internal ID may be null when Meta did not echo the opaque callback value. */
public record WebhookEvent(UUID messageId, String providerId, String status,
                           String errorCode, Instant occurredAt) {}
