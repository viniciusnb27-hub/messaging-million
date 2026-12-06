package com.example.messaging;

import java.util.ArrayList;
import java.util.List;
import org.springframework.core.env.Environment;

/**
 * App secrets accepted on the WhatsApp webhook. Each Business Manager usually has its own
 * Meta app, so the signature may come from any of them: META_APP_SECRET (single, as
 * before) plus META_APP_SECRETS (comma separated).
 */
public final class WebhookSecrets {
    private WebhookSecrets() {}

    public static List<String> from(Environment environment) {
        List<String> secrets = new ArrayList<>();
        add(secrets, environment.getProperty("messaging.meta.app-secret", ""));
        for (String value : environment.getProperty("messaging.meta.app-secrets", "").split(",")) {
            add(secrets, value);
        }
        return List.copyOf(secrets);
    }

    private static void add(List<String> secrets, String value) {
        String trimmed = value == null ? "" : value.trim();
        if (!trimmed.isEmpty() && !secrets.contains(trimmed)) secrets.add(trimmed);
    }
}
