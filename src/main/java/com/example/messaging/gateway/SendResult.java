package com.example.messaging.gateway;

import java.time.Duration;

/** ACCEPTED means provider acceptance, never proof of delivery to a recipient. */
public record SendResult(Outcome outcome, String providerId, String errorCode, Duration retryAfter) {}
