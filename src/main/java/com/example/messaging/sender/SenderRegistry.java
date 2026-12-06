package com.example.messaging.sender;

import java.sql.Timestamp;
import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Objects;
import java.util.Optional;
import java.util.regex.Pattern;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.core.RowMapper;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Meta Business Managers (BMs) and their WhatsApp senders. Tokens never pass through
 * here: they are resolved from the environment by {@code bm_key}.
 */
public final class SenderRegistry {
    public static final Pattern BM_KEY = Pattern.compile("[a-z0-9][a-z0-9_-]{0,63}");
    public static final Pattern META_ID = Pattern.compile("[0-9]{5,32}");
    private static final Duration WINDOW = Duration.ofHours(24);

    public record BusinessAccount(String bmKey, String displayName, int dailyLimit, boolean enabled) {}

    public record Sender(String phoneNumberId, String bmKey, String wabaId, String displayPhoneNumber,
                         int messagesPerSecond, String messagePath, boolean enabled,
                         boolean accountEnabled, int dailyLimit) {
        public boolean usable() { return enabled && accountEnabled; }
    }

    public enum DailyOutcome { RESERVED, ALREADY_COUNTED, EXHAUSTED, DISABLED }

    /** retryAfter is set only for EXHAUSTED: when the oldest counted recipient leaves the window. */
    public record DailyReservation(DailyOutcome outcome, Duration retryAfter) {
        public boolean allowed() {
            return outcome == DailyOutcome.RESERVED || outcome == DailyOutcome.ALREADY_COUNTED;
        }
    }

    private static final RowMapper<Sender> SENDER_MAPPER = (rs, row) -> new Sender(
            rs.getString("phone_number_id"), rs.getString("bm_key"), rs.getString("waba_id"),
            rs.getString("display_phone_number"), rs.getInt("messages_per_second"),
            rs.getString("message_path"), rs.getBoolean("enabled"),
            rs.getBoolean("account_enabled"), rs.getInt("daily_limit"));

    private static final RowMapper<BusinessAccount> ACCOUNT_MAPPER = (rs, row) -> new BusinessAccount(
            rs.getString("bm_key"), rs.getString("display_name"), rs.getInt("daily_limit"),
            rs.getBoolean("enabled"));

    private static final String SENDER_SELECT = """
            SELECT s.phone_number_id, s.bm_key, s.waba_id, s.display_phone_number,
                   s.messages_per_second, s.message_path, s.enabled,
                   a.enabled AS account_enabled, a.daily_limit
            FROM meta_senders s JOIN meta_business_accounts a ON a.bm_key = s.bm_key
            """;

    private final JdbcTemplate jdbc;
    private final TransactionTemplate transactions;

    public SenderRegistry(JdbcTemplate jdbc) {
        this.jdbc = Objects.requireNonNull(jdbc, "jdbc");
        this.transactions = new TransactionTemplate(new DataSourceTransactionManager(
                Objects.requireNonNull(jdbc.getDataSource(), "jdbc dataSource")));
    }

    public BusinessAccount upsertAccount(String bmKey, String displayName, int dailyLimit, boolean enabled) {
        requireMatch(bmKey, BM_KEY, "bmKey");
        if (dailyLimit < 1 || dailyLimit > 10_000_000) throw new IllegalArgumentException("dailyLimit out of range");
        if (displayName != null && displayName.length() > 120) throw new IllegalArgumentException("displayName too long");
        return jdbc.queryForObject("""
                INSERT INTO meta_business_accounts (bm_key, display_name, daily_limit, enabled)
                VALUES (?, ?, ?, ?)
                ON CONFLICT (bm_key) DO UPDATE
                SET display_name = EXCLUDED.display_name, daily_limit = EXCLUDED.daily_limit,
                    enabled = EXCLUDED.enabled, updated_at = clock_timestamp()
                RETURNING bm_key, display_name, daily_limit, enabled
                """, ACCOUNT_MAPPER, bmKey, displayName, dailyLimit, enabled);
    }

    public Sender upsertSender(String phoneNumberId, String bmKey, String wabaId, String displayPhoneNumber,
                               int messagesPerSecond, String messagePath, boolean enabled) {
        requireMatch(phoneNumberId, META_ID, "phoneNumberId");
        requireMatch(bmKey, BM_KEY, "bmKey");
        requireMatch(wabaId, META_ID, "wabaId");
        if (messagesPerSecond < 1 || messagesPerSecond > 1000)
            throw new IllegalArgumentException("messagesPerSecond out of range");
        if (!"/messages".equals(messagePath) && !"/marketing_messages".equals(messagePath))
            throw new IllegalArgumentException("messagePath must be /messages or /marketing_messages");
        if (displayPhoneNumber != null && displayPhoneNumber.length() > 32)
            throw new IllegalArgumentException("displayPhoneNumber too long");
        Integer accounts = jdbc.queryForObject(
                "SELECT count(*) FROM meta_business_accounts WHERE bm_key = ?", Integer.class, bmKey);
        if (accounts == null || accounts == 0) throw new IllegalArgumentException("Unknown bmKey");
        jdbc.update("""
                INSERT INTO meta_senders (phone_number_id, bm_key, waba_id, display_phone_number,
                                          messages_per_second, message_path, enabled)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT (phone_number_id) DO UPDATE
                SET bm_key = EXCLUDED.bm_key, waba_id = EXCLUDED.waba_id,
                    display_phone_number = EXCLUDED.display_phone_number,
                    messages_per_second = EXCLUDED.messages_per_second,
                    message_path = EXCLUDED.message_path, enabled = EXCLUDED.enabled,
                    updated_at = clock_timestamp()
                """, phoneNumberId, bmKey, wabaId, displayPhoneNumber, messagesPerSecond, messagePath, enabled);
        return findSender(phoneNumberId).orElseThrow();
    }

    public Optional<Sender> findSender(String phoneNumberId) {
        if (phoneNumberId == null) return Optional.empty();
        return jdbc.query(SENDER_SELECT + " WHERE s.phone_number_id = ?", SENDER_MAPPER, phoneNumberId)
                .stream().findFirst();
    }

    public List<Sender> senders() {
        return jdbc.query(SENDER_SELECT + " ORDER BY s.bm_key, s.phone_number_id", SENDER_MAPPER);
    }

    public List<BusinessAccount> accounts() {
        return jdbc.query("""
                SELECT bm_key, display_name, daily_limit, enabled
                FROM meta_business_accounts ORDER BY bm_key
                """, ACCOUNT_MAPPER);
    }

    /** Unique recipients counted for the BM in the rolling 24 hours. */
    public long usedToday(String bmKey) {
        Long used = jdbc.queryForObject("""
                SELECT count(*) FROM meta_bm_recipient_usage
                WHERE bm_key = ? AND last_submitted_at > clock_timestamp() - interval '24 hours'
                """, Long.class, bmKey);
        return used == null ? 0 : used;
    }

    /**
     * Counts the recipient against the BM's rolling 24-hour limit before the provider call.
     * Serialized per BM by locking its account row. A recipient already inside the window
     * does not consume another unit (a retry of the same message never double-counts).
     */
    public DailyReservation reserveDaily(String bmKey, String recipient) {
        requireMatch(bmKey, BM_KEY, "bmKey");
        if (recipient == null || recipient.isBlank()) throw new IllegalArgumentException("recipient required");
        return transactions.execute(status -> {
            List<BusinessAccount> locked = jdbc.query("""
                    SELECT bm_key, display_name, daily_limit, enabled
                    FROM meta_business_accounts WHERE bm_key = ? FOR UPDATE
                    """, ACCOUNT_MAPPER, bmKey);
            if (locked.isEmpty() || !locked.getFirst().enabled()) {
                return new DailyReservation(DailyOutcome.DISABLED, null);
            }
            int limit = locked.getFirst().dailyLimit();
            Boolean inWindow = jdbc.query("""
                    SELECT last_submitted_at > clock_timestamp() - interval '24 hours' AS in_window
                    FROM meta_bm_recipient_usage WHERE bm_key = ? AND recipient = ?
                    """, rs -> rs.next() ? rs.getBoolean("in_window") : null, bmKey, recipient);
            if (Boolean.TRUE.equals(inWindow)) {
                touch(bmKey, recipient);
                return new DailyReservation(DailyOutcome.ALREADY_COUNTED, null);
            }
            if (usedToday(bmKey) >= limit) {
                Timestamp oldest = jdbc.queryForObject("""
                        SELECT min(last_submitted_at) FROM meta_bm_recipient_usage
                        WHERE bm_key = ? AND last_submitted_at > clock_timestamp() - interval '24 hours'
                        """, Timestamp.class, bmKey);
                Duration wait = oldest == null ? Duration.ofMinutes(10)
                        : Duration.between(Instant.now(), oldest.toInstant().plus(WINDOW));
                if (wait.isNegative() || wait.isZero()) wait = Duration.ofMinutes(1);
                return new DailyReservation(DailyOutcome.EXHAUSTED, wait);
            }
            touch(bmKey, recipient);
            // Housekeeping: rows outside the window no longer count. Bounded to keep this cheap.
            jdbc.update("""
                    DELETE FROM meta_bm_recipient_usage WHERE ctid IN (
                        SELECT ctid FROM meta_bm_recipient_usage
                        WHERE bm_key = ? AND last_submitted_at < clock_timestamp() - interval '48 hours'
                        LIMIT 100)
                    """, bmKey);
            return new DailyReservation(DailyOutcome.RESERVED, null);
        });
    }

    private void touch(String bmKey, String recipient) {
        jdbc.update("""
                INSERT INTO meta_bm_recipient_usage (bm_key, recipient, last_submitted_at)
                VALUES (?, ?, clock_timestamp())
                ON CONFLICT (bm_key, recipient) DO UPDATE SET last_submitted_at = clock_timestamp()
                """, bmKey, recipient);
    }

    private static void requireMatch(String value, Pattern pattern, String name) {
        if (value == null || !pattern.matcher(value).matches()) {
            throw new IllegalArgumentException("Invalid " + name);
        }
    }
}
