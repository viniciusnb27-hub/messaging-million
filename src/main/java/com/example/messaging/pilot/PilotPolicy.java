package com.example.messaging.pilot;

import com.fasterxml.jackson.databind.JsonNode;
import org.springframework.core.env.Environment;

import java.util.HashSet;
import java.util.Objects;
import java.util.Set;

/** Immutable restrictions for the first live pilot; mock mode ignores pilot settings. */
public final class PilotPolicy {
    private static final String PREFIX = "messaging.meta.pilot.";
    private static final PilotPolicy DISABLED = new PilotPolicy(false, null, Set.of(), null, null, 0);

    private final boolean enabled;
    private final String campaignId;
    private final Set<String> recipients;
    private final String templateName;
    private final String templateLanguage;
    private final int maxRequests;

    private PilotPolicy(boolean enabled, String campaignId, Set<String> recipients,
                        String templateName, String templateLanguage, int maxRequests) {
        this.enabled = enabled;
        this.campaignId = campaignId;
        this.recipients = Set.copyOf(recipients);
        this.templateName = templateName;
        this.templateLanguage = templateLanguage;
        this.maxRequests = maxRequests;
    }

    public static PilotPolicy from(Environment environment) {
        Objects.requireNonNull(environment, "environment");
        if (!"meta".equals(environment.getProperty("messaging.mode"))) {
            return DISABLED;
        }
        if (!environment.getProperty(PREFIX + "enabled", Boolean.class, true)) {
            return DISABLED;
        }

        String campaign = required(environment, "campaign-id");
        if (campaign.length() > 120) {
            throw invalid("campaign-id", "must contain at most 120 characters");
        }

        String[] configuredRecipients = required(environment, "recipients").split(",", -1);
        if (configuredRecipients.length < 1 || configuredRecipients.length > 5) {
            throw invalid("recipients", "must contain 1 to 5 unique E.164 entries");
        }
        Set<String> recipients = new HashSet<>();
        for (String configured : configuredRecipients) {
            String recipient = configured.trim();
            if (!recipient.matches("^\\+[1-9]\\d{6,14}$") || !recipients.add(recipient)) {
                throw invalid("recipients", "must contain 1 to 5 unique E.164 entries without empty entries");
            }
        }

        String name = required(environment, "template-name");
        if (!name.matches("[a-z0-9_]{1,512}")) {
            throw invalid("template-name", "must match the API template-name format");
        }
        String language = required(environment, "template-language");
        if (!language.matches("[a-zA-Z_]{2,16}")) {
            throw invalid("template-language", "must match the API language-code format");
        }
        final int maxRequests;
        try {
            maxRequests = Integer.parseInt(environment.getProperty(PREFIX + "max-requests", "10").trim());
        } catch (NumberFormatException invalidNumber) {
            // Never include the configured value or conversion cause in startup errors.
            throw invalid("max-requests", "must be an integer between 1 and 100");
        }
        if (maxRequests < 1 || maxRequests > 100) {
            throw invalid("max-requests", "must be between 1 and 100");
        }
        return new PilotPolicy(true, campaign, recipients, name, language, maxRequests);
    }

    public boolean enabled() {
        return enabled;
    }

    public String campaignId() {
        return campaignId;
    }

    public int maxRequests() {
        return maxRequests;
    }

    public String templateName() {
        return templateName;
    }

    public String templateLanguage() {
        return templateLanguage;
    }

    public int allowedRecipientsCount() {
        return recipients.size();
    }

    public String rejectionCode(String campaign, String recipient, JsonNode template) {
        if (!enabled) {
            return null;
        }
        if (!campaignId.equals(campaign)) {
            return "PILOT_CAMPAIGN_NOT_ALLOWED";
        }
        if (recipient == null || !recipients.contains(recipient)) {
            return "PILOT_RECIPIENT_NOT_ALLOWED";
        }
        if (template == null || !template.isObject()
                || !template.path("name").isTextual()
                || !templateName.equals(template.path("name").asText())
                || !template.path("language").path("code").isTextual()
                || !templateLanguage.equals(template.path("language").path("code").asText())) {
            return "PILOT_TEMPLATE_NOT_ALLOWED";
        }
        return null;
    }

    private static String required(Environment environment, String name) {
        String value = environment.getProperty(PREFIX + name);
        if (value == null || value.isBlank()) {
            throw invalid(name, "is required when live pilot mode is enabled");
        }
        return value;
    }

    private static IllegalArgumentException invalid(String name, String requirement) {
        // Configuration errors identify the setting, never its recipient value.
        return new IllegalArgumentException(PREFIX + name + " " + requirement);
    }
}
