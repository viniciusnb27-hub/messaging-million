package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.time.DateTimeException;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;
import java.util.Locale;
import java.util.Set;
import java.util.UUID;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

public final class WebhookSupport {
    private static final ObjectMapper MAPPER = new ObjectMapper();
    private static final Set<String> STATUSES = Set.of("SENT", "DELIVERED", "READ", "FAILED");

    private WebhookSupport() {}

    /** Authenticate the exact HTTP body bytes before calling parse or changing state. */
    public static boolean verify(byte[] body, String signature, String appSecret) {
        if (body == null || appSecret == null || appSecret.isBlank()
                || signature == null || !signature.startsWith("sha256=")
                || signature.length() != 71) {
            return false;
        }
        final byte[] supplied;
        try {
            supplied = HexFormat.of().parseHex(signature.substring(7));
        } catch (IllegalArgumentException invalidHex) {
            return false;
        }
        try {
            Mac mac = Mac.getInstance("HmacSHA256");
            mac.init(new SecretKeySpec(appSecret.getBytes(StandardCharsets.UTF_8), "HmacSHA256"));
            return MessageDigest.isEqual(mac.doFinal(body), supplied);
        } catch (GeneralSecurityException unavailableAlgorithm) {
            throw new IllegalStateException("HmacSHA256 is unavailable", unavailableAlgorithm);
        }
    }

    /** Only call after verify succeeds. Malformed individual status events are ignored. */
    public static List<WebhookEvent> parse(byte[] body) {
        if (body == null) {
            throw new IllegalArgumentException("Webhook body is required");
        }
        final JsonNode root;
        try {
            root = MAPPER.readTree(body);
        } catch (IOException malformedJson) {
            throw new IllegalArgumentException("Invalid webhook JSON", malformedJson);
        }
        if (root == null || !"whatsapp_business_account".equals(root.path("object").asText())) {
            return List.of();
        }
        List<WebhookEvent> events = new ArrayList<>();
        for (JsonNode entry : root.path("entry")) {
            for (JsonNode change : entry.path("changes")) {
                if (!"messages".equals(change.path("field").asText())) {
                    continue;
                }
                for (JsonNode status : change.path("value").path("statuses")) {
                    WebhookEvent event = parseStatus(status);
                    if (event != null) {
                        events.add(event);
                    }
                }
            }
        }
        return List.copyOf(events);
    }

    private static WebhookEvent parseStatus(JsonNode node) {
        String providerId = nonBlankText(node.path("id"));
        String status = node.path("status").asText("").toUpperCase(Locale.ROOT);
        if (providerId == null || !STATUSES.contains(status)) {
            return null;
        }
        Instant occurredAt;
        try {
            long timestamp = Long.parseLong(node.path("timestamp").asText(""));
            if (timestamp < 0) {
                return null;
            }
            occurredAt = Instant.ofEpochSecond(timestamp);
        } catch (NumberFormatException | DateTimeException malformedTimestamp) {
            return null;
        }
        UUID messageId = null;
        String callback = nonBlankText(node.path("biz_opaque_callback_data"));
        if (callback != null && callback.length() == 36) {
            try {
                messageId = UUID.fromString(callback);
            } catch (IllegalArgumentException ignored) {
                // Missing/non-UUID callback data: correlate using the provider ID in storage.
            }
        }
        String errorCode = nonBlankText(node.path("errors").path(0).path("code"));
        return new WebhookEvent(messageId, providerId, status, errorCode, occurredAt);
    }

    private static String nonBlankText(JsonNode node) {
        String text = node.isValueNode() && !node.isNull() ? node.asText() : null;
        return text == null || text.isBlank() ? null : text;
    }
}
