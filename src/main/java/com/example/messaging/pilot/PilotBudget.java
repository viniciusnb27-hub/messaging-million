package com.example.messaging.pilot;

import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.TransactionDefinition;
import org.springframework.transaction.support.TransactionTemplate;

import java.util.List;
import java.util.Objects;

/**
 * A durable, application-level ceiling on real provider invocations for one
 * pilot campaign. A reservation is intentionally never refunded: after an
 * uncertain HTTP result, the provider may already have accepted the message.
 * This ceiling is unrelated to any provider account quota.
 */
public final class PilotBudget {
    public enum Reservation { RESERVED, EXHAUSTED, CONFIG_MISMATCH }

    private final JdbcTemplate jdbc;
    private final TransactionTemplate reservations;

    public PilotBudget(JdbcTemplate jdbc) {
        this.jdbc = Objects.requireNonNull(jdbc, "jdbc");
        reservations = new TransactionTemplate(new DataSourceTransactionManager(
                Objects.requireNonNull(jdbc.getDataSource(), "jdbc dataSource")));
        // The debit must commit before the caller can invoke an external provider.
        // An enclosing transaction rolling back later cannot refund that effect.
        reservations.setPropagationBehavior(TransactionDefinition.PROPAGATION_REQUIRES_NEW);
    }

    /** Reopening a campaign preserves both its original ceiling and usage. */
    public void initialize(String campaignId, int maxRequests) {
        validate(campaignId, maxRequests);
        reservations.executeWithoutResult(transaction -> {
            jdbc.update("""
                    INSERT INTO meta_pilot_budgets (campaign_id, max_requests)
                    VALUES (?, ?) ON CONFLICT (campaign_id) DO NOTHING
                    """, campaignId, maxRequests);
            List<Integer> limits = jdbc.query("""
                    SELECT max_requests FROM meta_pilot_budgets WHERE campaign_id = ?
                    """, (rs, row) -> rs.getInt("max_requests"), campaignId);
            if (limits.isEmpty() || limits.getFirst() != maxRequests) {
                throw new IllegalStateException("Pilot budget differs from its persisted configuration");
            }
        });
    }

    /**
     * Reserves exactly one possible external invocation. PostgreSQL serializes
     * conflicting row updates, so separate workers and restarted instances all
     * share the same ceiling. Call this immediately before the provider gateway.
     */
    public Reservation reserve(String campaignId, int maxRequests) {
        validate(campaignId, maxRequests);
        return Objects.requireNonNull(reservations.execute(transaction -> reserveInTransaction(campaignId, maxRequests)));
    }

    private Reservation reserveInTransaction(String campaignId, int maxRequests) {
        int changed = jdbc.update("""
                UPDATE meta_pilot_budgets
                SET used_requests = used_requests + 1, updated_at = clock_timestamp()
                WHERE campaign_id = ? AND max_requests = ? AND used_requests < max_requests
                """, campaignId, maxRequests);
        if (changed == 1) {
            return Reservation.RESERVED;
        }
        List<Integer> limits = jdbc.query("""
                SELECT max_requests FROM meta_pilot_budgets WHERE campaign_id = ?
                """, (rs, row) -> rs.getInt("max_requests"), campaignId);
        return limits.size() == 1 && limits.getFirst() == maxRequests
                ? Reservation.EXHAUSTED : Reservation.CONFIG_MISMATCH;
    }

    public long used(String campaignId) {
        requireCampaign(campaignId);
        List<Long> counts = jdbc.query("""
                SELECT used_requests FROM meta_pilot_budgets WHERE campaign_id = ?
                """, (rs, row) -> rs.getLong("used_requests"), campaignId);
        if (counts.isEmpty()) {
            throw new IllegalStateException("Pilot budget has not been initialized");
        }
        return counts.getFirst();
    }

    private static void validate(String campaignId, int maxRequests) {
        requireCampaign(campaignId);
        if (maxRequests < 1 || maxRequests > 100) {
            throw new IllegalArgumentException("Pilot max requests must be between 1 and 100");
        }
    }

    private static void requireCampaign(String campaignId) {
        if (campaignId == null || campaignId.isBlank() || campaignId.length() > 120) {
            throw new IllegalArgumentException("Pilot campaign ID must contain 1 to 120 characters");
        }
    }
}
