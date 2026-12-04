package com.example.messaging.pilot;

import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;

import javax.sql.DataSource;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;

import static com.example.messaging.pilot.PilotBudget.Reservation.*;
import static org.junit.jupiter.api.Assertions.*;

class PilotBudgetIntegrationTest {
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private JdbcTemplate jdbc;
    private PilotBudget budget;

    @BeforeAll
    static void startPostgres() throws Exception {
        postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "").start();
        dataSource = postgres.getPostgresDatabase();
        Flyway.configure().dataSource(dataSource).load().migrate();
    }

    @AfterAll
    static void stopPostgres() throws Exception {
        if (postgres != null) postgres.close();
    }

    @BeforeEach
    void resetBudgets() {
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("TRUNCATE meta_pilot_budgets");
        budget = new PilotBudget(jdbc);
    }

    @Test
    void concurrentWorkersCannotReserveMoreThanThePersistedCeiling() throws Exception {
        budget.initialize("pilot", 10);
        var ready = new CountDownLatch(40);
        var start = new CountDownLatch(1);
        var executor = Executors.newVirtualThreadPerTaskExecutor();
        List<Future<PilotBudget.Reservation>> futures = new ArrayList<>();
        try {
            for (int i = 0; i < 40; i++) {
                futures.add(executor.submit(() -> {
                    ready.countDown();
                    start.await();
                    return new PilotBudget(new JdbcTemplate(dataSource)).reserve("pilot", 10);
                }));
            }
            assertTrue(ready.await(10, TimeUnit.SECONDS), "Workers did not initialize");
            start.countDown();
            List<PilotBudget.Reservation> results = new ArrayList<>();
            for (var future : futures) results.add(future.get(15, TimeUnit.SECONDS));

            assertEquals(10L, results.stream().filter(RESERVED::equals).count());
            assertEquals(30L, results.stream().filter(EXHAUSTED::equals).count());
            assertEquals(10L, budget.used("pilot"));
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS));
        }
    }

    @Test
    void recreatingTheRepositoryAndInitializingAgainPreserveUsage() {
        budget.initialize("pilot", 3);
        assertEquals(RESERVED, budget.reserve("pilot", 3));
        assertEquals(RESERVED, budget.reserve("pilot", 3));

        var restarted = new PilotBudget(new JdbcTemplate(dataSource));
        restarted.initialize("pilot", 3);

        assertEquals(2L, restarted.used("pilot"));
        assertEquals(RESERVED, restarted.reserve("pilot", 3));
        assertEquals(EXHAUSTED, budget.reserve("pilot", 3));
        assertEquals(3L, restarted.used("pilot"));
    }

    @Test
    void rollingBackACallerTransactionCannotRefundACommittedReservation() {
        budget.initialize("pilot", 1);
        var outer = new TransactionTemplate(new DataSourceTransactionManager(dataSource));

        assertThrows(IllegalStateException.class, () -> outer.executeWithoutResult(transaction -> {
            assertEquals(RESERVED, budget.reserve("pilot", 1));
            // This represents a later failure after the caller could have sent HTTP.
            throw new IllegalStateException("Caller failed after reserving");
        }));

        assertEquals(1L, budget.used("pilot"));
        assertEquals(EXHAUSTED, budget.reserve("pilot", 1));
    }

    @Test
    void initializationAlsoSurvivesAnEnclosingRollback() {
        var outer = new TransactionTemplate(new DataSourceTransactionManager(dataSource));

        assertThrows(IllegalStateException.class, () -> outer.executeWithoutResult(transaction -> {
            budget.initialize("pilot", 2);
            throw new IllegalStateException("Caller failed after initialization");
        }));

        assertEquals(0L, budget.used("pilot"));
        assertThrows(IllegalStateException.class, () -> budget.initialize("pilot", 3));
    }

    @Test
    void aDifferentConfiguredCeilingCannotExpandShrinkOrResetAnExistingPilot() {
        budget.initialize("pilot", 2);
        assertEquals(RESERVED, budget.reserve("pilot", 2));

        assertThrows(IllegalStateException.class, () -> budget.initialize("pilot", 100));
        assertThrows(IllegalStateException.class, () -> budget.initialize("pilot", 1));
        assertEquals(CONFIG_MISMATCH, budget.reserve("pilot", 100));
        assertEquals(CONFIG_MISMATCH, budget.reserve("pilot", 1));

        assertEquals(1L, budget.used("pilot"));
        assertEquals(2, jdbc.queryForObject(
                "SELECT max_requests FROM meta_pilot_budgets WHERE campaign_id = 'pilot'", Integer.class));
        assertEquals(RESERVED, budget.reserve("pilot", 2));
        assertEquals(EXHAUSTED, budget.reserve("pilot", 2));
        assertEquals(2L, budget.used("pilot"));
    }

    @Test
    void racingInitializationsKeepExactlyOneCeiling() throws Exception {
        var start = new CountDownLatch(1);
        var executor = Executors.newVirtualThreadPerTaskExecutor();
        try {
            Future<Boolean> small = executor.submit(() -> initializeAfter(start, 2));
            Future<Boolean> large = executor.submit(() -> initializeAfter(start, 10));
            start.countDown();
            assertNotEquals(small.get(10, TimeUnit.SECONDS), large.get(10, TimeUnit.SECONDS),
                    "Exactly one conflicting initialization must succeed");
            assertEquals(1L, jdbc.queryForObject("SELECT count(*) FROM meta_pilot_budgets", Long.class));
            assertEquals(0L, budget.used("pilot"));
        } finally {
            start.countDown();
            executor.shutdownNow();
            assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS));
        }
    }

    @Test
    void missingAndExhaustedBudgetsFailClosedWithoutCreatingOrIncrementingRows() {
        assertEquals(CONFIG_MISMATCH, budget.reserve("missing", 2));
        assertThrows(IllegalStateException.class, () -> budget.used("missing"));
        assertEquals(0L, jdbc.queryForObject("SELECT count(*) FROM meta_pilot_budgets", Long.class));

        budget.initialize("pilot", 1);
        assertEquals(RESERVED, budget.reserve("pilot", 1));
        for (int i = 0; i < 5; i++) assertEquals(EXHAUSTED, budget.reserve("pilot", 1));
        assertEquals(1L, budget.used("pilot"));
    }

    @Test
    void independentCampaignsKeepIndependentCeilings() {
        budget.initialize("first", 1);
        budget.initialize("second", 2);

        assertEquals(RESERVED, budget.reserve("first", 1));
        assertEquals(EXHAUSTED, budget.reserve("first", 1));
        assertEquals(RESERVED, budget.reserve("second", 2));
        assertEquals(1L, budget.used("first"));
        assertEquals(1L, budget.used("second"));
    }

    @Test
    void invalidLimitsAndCampaignsCannotCreateBudgets() {
        assertThrows(IllegalArgumentException.class, () -> budget.initialize("pilot", 0));
        assertThrows(IllegalArgumentException.class, () -> budget.initialize("pilot", 101));
        assertThrows(IllegalArgumentException.class, () -> budget.initialize(" ", 10));
        assertThrows(IllegalArgumentException.class, () -> budget.initialize("x".repeat(121), 10));
        assertThrows(IllegalArgumentException.class, () -> budget.reserve("pilot", 0));
        assertEquals(0L, jdbc.queryForObject("SELECT count(*) FROM meta_pilot_budgets", Long.class));
    }

    @Test
    void databaseRejectsCountersOutsideTheirPersistedCeiling() {
        budget.initialize("pilot", 2);
        assertThrows(DataIntegrityViolationException.class,
                () -> jdbc.update("UPDATE meta_pilot_budgets SET used_requests = 3 WHERE campaign_id = 'pilot'"));
        assertThrows(DataIntegrityViolationException.class,
                () -> jdbc.update("UPDATE meta_pilot_budgets SET used_requests = -1 WHERE campaign_id = 'pilot'"));
        assertEquals(0L, budget.used("pilot"));
    }

    private boolean initializeAfter(CountDownLatch start, int limit) throws InterruptedException {
        start.await();
        try {
            new PilotBudget(new JdbcTemplate(dataSource)).initialize("pilot", limit);
            return true;
        } catch (IllegalStateException mismatch) {
            return false;
        }
    }
}
