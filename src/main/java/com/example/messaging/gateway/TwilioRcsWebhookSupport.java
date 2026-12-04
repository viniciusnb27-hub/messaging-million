package com.example.messaging.gateway;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.security.GeneralSecurityException;
import java.security.MessageDigest;
import java.util.Arrays;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;

/** Twilio form callbacks; parse the raw POST body separately from query parameters. */
public final class TwilioRcsWebhookSupport {
    public static final int MAX_FORM_BYTES = 65_536;
    private static final int MAX_PARAMETERS = 100;
    private static final int MAX_NAME_CHARS = 256;
    private static final int MAX_VALUE_CHARS = 16_384;

    private TwilioRcsWebhookSupport() {}

    /** Strict UTF-8, percent decoding and unique decoded names; unknown fields remain signed. */
    public static Map<String, String> parseForm(byte[] body) {
        if (body == null || body.length == 0 || body.length > MAX_FORM_BYTES) {
            throw new IllegalArgumentException("Invalid Twilio callback body size");
        }
        Map<String, String> fields = new LinkedHashMap<>();
        int start = 0;
        for (int end = 0; end <= body.length; end++) {
            if (end < body.length && body[end] != '&') {
                continue;
            }
            if (fields.size() >= MAX_PARAMETERS || start == end) {
                throw new IllegalArgumentException("Invalid Twilio callback parameter count");
            }
            int equals = start;
            while (equals < end && body[equals] != '=') {
                equals++;
            }
            if (equals == start || equals == end) {
                throw new IllegalArgumentException("Malformed Twilio callback form pair");
            }
            String name = decode(body, start, equals);
            String value = decode(body, equals + 1, end);
            if (name.isBlank() || name.length() > MAX_NAME_CHARS || value.length() > MAX_VALUE_CHARS
                    || name.chars().anyMatch(Character::isISOControl)
                    || fields.putIfAbsent(name, value) != null) {
                throw new IllegalArgumentException("Invalid or duplicate Twilio callback field");
            }
            start = end + 1;
        }
        return Map.copyOf(fields);
    }

    /**
     * Exact configured public URL (including the original query) plus all decoded POST fields.
     * Never pass query parameters again in form. The primary Auth Token signs callbacks.
     */
    public static boolean verifySignature(String exactPublicUrl, Map<String, String> form,
                                           String signature, String authToken) {
        if (exactPublicUrl == null || exactPublicUrl.isBlank() || exactPublicUrl.length() > 8192
                || form == null || form.size() > MAX_PARAMETERS || signature == null
                || signature.length() != 28 || authToken == null || authToken.isBlank()
                || form.entrySet().stream().anyMatch(e -> e.getKey() == null || e.getValue() == null)) {
            return false;
        }
        final byte[] supplied;
        try {
            supplied = Base64.getDecoder().decode(signature);
        } catch (IllegalArgumentException malformedSignature) {
            return false;
        }
        if (supplied.length != 20) {
            return false;
        }
        try {
            Mac mac = Mac.getInstance("HmacSHA1");
            mac.init(new SecretKeySpec(authToken.getBytes(StandardCharsets.UTF_8), "HmacSHA1"));
            mac.update(exactPublicUrl.getBytes(StandardCharsets.UTF_8));
            // UTF-8 byte order matches the documented Unix-style, case-sensitive ordering.
            form.keySet().stream().sorted((a, b) -> Arrays.compareUnsigned(
                    a.getBytes(StandardCharsets.UTF_8), b.getBytes(StandardCharsets.UTF_8)))
                    .forEach(key -> {
                        mac.update(key.getBytes(StandardCharsets.UTF_8));
                        mac.update(form.get(key).getBytes(StandardCharsets.UTF_8));
                    });
            return MessageDigest.isEqual(mac.doFinal(), supplied);
        } catch (GeneralSecurityException unavailableAlgorithm) {
            throw new IllegalStateException("HmacSHA1 is unavailable", unavailableAlgorithm);
        }
    }

    /** Call only after authentication and account/channel/message correlation checks. */
    public static String canonicalStatus(Map<String, String> form) {
        if (form == null) {
            return null;
        }
        String status = form.get("MessageStatus");
        if (status == null || status.isBlank()) {
            return null;
        }
        String canonical = switch (status.toLowerCase(Locale.ROOT)) {
            case "accepted", "queued", "sending", "scheduled" -> "ACCEPTED";
            case "sent" -> "SENT";
            case "delivered" -> "DELIVERED";
            case "read" -> "READ";
            case "failed", "undelivered", "canceled" -> "FAILED";
            default -> null;
        };
        if (canonical != null && !"FAILED".equals(canonical)
                && "READ".equals(form.get("EventType"))) {
            return "READ";
        }
        return canonical;
    }

    public static boolean isMessageSid(String value) {
        return value != null && value.matches("(?:SM|MM)[0-9a-fA-F]{32}");
    }

    private static String decode(byte[] body, int start, int end) {
        ByteArrayOutputStream decoded = new ByteArrayOutputStream(end - start);
        for (int index = start; index < end; index++) {
            int current = body[index] & 0xff;
            if (current == '+') {
                decoded.write(' ');
            } else if (current == '%') {
                if (index + 2 >= end) {
                    throw new IllegalArgumentException("Truncated Twilio form escape");
                }
                int high = Character.digit((char) body[++index], 16);
                int low = Character.digit((char) body[++index], 16);
                if (high < 0 || low < 0) {
                    throw new IllegalArgumentException("Invalid Twilio form escape");
                }
                decoded.write((high << 4) | low);
            } else {
                decoded.write(current);
            }
        }
        try {
            return StandardCharsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(decoded.toByteArray())).toString();
        } catch (CharacterCodingException invalidUtf8) {
            throw new IllegalArgumentException("Invalid UTF-8 Twilio callback", invalidUtf8);
        }
    }
}
