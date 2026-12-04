package com.example.messaging.rcs;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.TransactionDefinition;
import org.springframework.transaction.support.TransactionTemplate;

import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.util.HexFormat;
import java.util.List;
import java.util.Objects;
import java.util.Set;
import java.util.TreeSet;

/** RCS payload policy plus a durable, bounded pilot; this is not a provider quota. */
public final class RcsPilot {
    public enum Reservation { RESERVED, EXHAUSTED, CONFIG_MISMATCH }

    private static final String PREFIX = "messaging.rcs.pilot.";
    private final JdbcTemplate jdbc;
    private final TransactionTemplate reservations;
    private final boolean active;
    private final boolean enabled;
    private final String campaignId;
    private final Set<String> recipients;
    private final String body;
    private final int maxRequests;
    private final String scopeFingerprint;

    public RcsPilot(JdbcTemplate jdbc, Environment environment, ObjectMapper mapper) {
        this.jdbc = Objects.requireNonNull(jdbc, "jdbc");
        Objects.requireNonNull(environment, "environment");
        Objects.requireNonNull(mapper, "mapper");
        active = "twilio-rcs".equals(environment.getProperty("messaging.mode"));
        enabled = active && environment.getProperty(PREFIX + "enabled", Boolean.class, true);
        if (!enabled) {
            campaignId = null;
            recipients = Set.of();
            body = null;
            maxRequests = 0;
            scopeFingerprint = null;
            reservations = null;
            return;
        }

        campaignId = required(environment, "campaign-id");
        if (campaignId.length() > 120) throw invalid("campaign-id", "must have at most 120 characters");
        String[] values = required(environment, "recipients").split(",", -1);
        if (values.length > 5) throw invalid("recipients", "must contain 1 to 5 unique E.164 entries");
        TreeSet<String> configured = new TreeSet<>();
        for (String value : values) {
            String phone = value.trim();
            if (!validRecipient(phone) || !configured.add(phone)) {
                throw invalid("recipients", "must contain 1 to 5 unique E.164 entries");
            }
        }
        recipients = Set.copyOf(configured);
        body = required(environment, "body");
        if (!validBody(body)) throw invalid("body", "must contain 1 to 1600 characters");
        try {
            maxRequests = Integer.parseInt(environment.getProperty(PREFIX + "max-requests", "10").trim());
        } catch (NumberFormatException badNumber) {
            throw invalid("max-requests", "must be an integer between 1 and 100");
        }
        if (maxRequests < 1 || maxRequests > 100) {
            throw invalid("max-requests", "must be between 1 and 100");
        }
        try {
            var scope = mapper.createObjectNode();
            scope.put("version", 1);
            scope.set("recipients", mapper.valueToTree(configured));
            scope.put("body", body);
            scopeFingerprint = HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(mapper.writeValueAsBytes(scope)));
        } catch (JsonProcessingException | NoSuchAlgorithmException unexpected) {
            throw new IllegalStateException("Cannot calculate RCS pilot configuration identity");
        }
        reservations = new TransactionTemplate(new DataSourceTransactionManager(
                Objects.requireNonNull(jdbc.getDataSource(), "jdbc dataSource")));
        reservations.setPropagationBehavior(TransactionDefinition.PROPAGATION_REQUIRES_NEW);
    }

    /** Must be called after Flyway initialization, before making this pilot available. */
    public void initialize() {
        if (!enabled) return;
        reservations.executeWithoutResult(transaction -> {
            jdbc.update("""
                    INSERT INTO rcs_pilot_budgets (campaign_id, max_requests, scope_fingerprint)
                    VALUES (?, ?, ?) ON CONFLICT (campaign_id) DO NOTHING
                    """, campaignId, maxRequests, scopeFingerprint);
            if (!matchesPersistedConfiguration()) {
                throw new IllegalStateException("RCS pilot configuration differs from its persisted scope or ceiling");
            }
        });
    }

    public boolean active() { return active; }
    public boolean enabled() { return enabled; }
    public String campaignId() { return campaignId; }
    public int maxRequests() { return maxRequests; }
    public int allowedRecipientsCount() { return recipients.size(); }

    public long usedRequests() {
        if (!enabled) return 0;
        List<Long> used = jdbc.query("""
                SELECT used_requests FROM rcs_pilot_budgets
                WHERE campaign_id = ? AND max_requests = ? AND scope_fingerprint = ?
                """, (rs, row) -> rs.getLong("used_requests"), campaignId, maxRequests, scopeFingerprint);
        if (used.size() != 1) throw new IllegalStateException("RCS pilot is not initialized with this configuration");
        return used.getFirst();
    }

    /** API and gateway both use this; payload identity remains enforced outside pilot mode. */
    public String rejectionCode(String campaign, String recipient, JsonNode payload) {
        if (!active) return "RCS_MODE_REQUIRED";
        if (campaign == null || campaign.isBlank() || campaign.length() > 120) return "RCS_INVALID_CAMPAIGN";
        if (!validRecipient(recipient)) return "RCS_INVALID_RECIPIENT";
        if (!validPayload(payload)) return "RCS_INVALID_PAYLOAD";
        if (!enabled) return null;
        if (!campaignId.equals(campaign)) return "RCS_PILOT_CAMPAIGN_NOT_ALLOWED";
        if (!recipients.contains(recipient)) return "RCS_PILOT_RECIPIENT_NOT_ALLOWED";
        if (!body.equals(payload.path("body").textValue())) return "RCS_PILOT_BODY_NOT_ALLOWED";
        return null;
    }

    public static boolean validPayload(JsonNode payload) {
        return payload != null && payload.isObject() && payload.size() == 2
                && payload.path("channel").isTextual() && "rcs".equals(payload.path("channel").textValue())
                && payload.path("body").isTextual() && validBody(payload.path("body").textValue());
    }

    public static boolean validBody(String value) {
        return value != null && !value.isBlank() && value.length() <= 1600
                && java.nio.charset.StandardCharsets.UTF_8.newEncoder().canEncode(value);
    }

    public static boolean validRecipient(String value) {
        return value != null && value.matches("^\\+[1-9][0-9]{6,14}$");
    }

    /** One committed permit per possible external invocation; never refunded. */
    public Reservation reserve() {
        if (!active) return Reservation.CONFIG_MISMATCH;
        if (!enabled) return Reservation.RESERVED;
        return Objects.requireNonNull(reservations.execute(transaction -> {
            int changed = jdbc.update("""
                    UPDATE rcs_pilot_budgets SET used_requests = used_requests + 1, updated_at = clock_timestamp()
                    WHERE campaign_id = ? AND max_requests = ? AND scope_fingerprint = ?
                      AND used_requests < max_requests
                    """, campaignId, maxRequests, scopeFingerprint);
            if (changed == 1) return Reservation.RESERVED;
            return matchesPersistedConfiguration() ? Reservation.EXHAUSTED : Reservation.CONFIG_MISMATCH;
        }));
    }

    private boolean matchesPersistedConfiguration() {
        Long count = jdbc.queryForObject("""
                SELECT count(*) FROM rcs_pilot_budgets
                WHERE campaign_id = ? AND max_requests = ? AND scope_fingerprint = ?
                """, Long.class, campaignId, maxRequests, scopeFingerprint);
        return count != null && count == 1;
    }

    private static String required(Environment environment, String name) {
        String value = environment.getProperty(PREFIX + name);
        if (value == null || value.isBlank()) throw invalid(name, "is required when the RCS pilot is enabled");
        return value;
    }

    private static IllegalArgumentException invalid(String name, String reason) {
        return new IllegalArgumentException(PREFIX + name + " " + reason);
    }
}
