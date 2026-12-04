package com.example.messaging;

import com.example.messaging.gateway.MockGateway;
import com.example.messaging.queue.LocalMessageQueue;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.NewMessage;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.zaxxer.hikari.HikariConfig;
import com.zaxxer.hikari.HikariDataSource;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.condition.EnabledIfSystemProperty;
import org.springframework.jdbc.core.JdbcTemplate;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentLinkedQueue;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;

/** Opt-in local pipeline measurement; simulated delivery is not WhatsApp delivery evidence. */
@EnabledIfSystemProperty(named = "capacity", matches = "true")
class PipelineCapacityTest {
    private static final int WORKERS = 16;
    private static final int INSERT_BATCH = 500;
    private static final String TEMPLATE =
            "{\"name\":\"offline_capacity_test\",\"language\":{\"code\":\"en_US\"}}";

    @Test
    void measuresTheRealPipelineWithPostgresAndOfflineTransports() throws Exception {
        int total = Integer.getInteger("capacity.messages", 5_000);
        int rate = Integer.getInteger("capacity.rate", 50);
        int timeoutSeconds = Integer.getInteger("capacity.timeoutSeconds", 300);
        assertTrue(total > 0, "capacity.messages must be positive");
        assertTrue(rate >= 1 && rate <= 100_000, "capacity.rate must be between 1 and 100000");
        assertTrue(timeoutSeconds > 0, "capacity.timeoutSeconds must be positive");
        Duration processingLimit = Duration.ofSeconds(timeoutSeconds);

        var metrics = new SimpleMeterRegistry();
        try (EmbeddedPostgres postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "").start()) {
            HikariConfig poolConfig = new HikariConfig();
            poolConfig.setDataSource(postgres.getPostgresDatabase());
            poolConfig.setMaximumPoolSize(40);
            poolConfig.setMinimumIdle(4);
            poolConfig.setConnectionTimeout(10_000);
            poolConfig.setPoolName("capacity-postgres");
            try (HikariDataSource dataSource = new HikariDataSource(poolConfig)) {
                Flyway.configure().dataSource(dataSource).load().migrate();
                var jdbc = new JdbcTemplate(dataSource);
                var mapper = new ObjectMapper();
                var store = new MessageStore(jdbc, mapper);
                var queue = new LocalMessageQueue();
                String campaign = "offline-capacity-" + UUID.randomUUID();
                var pipeline = new Pipeline(store, queue, new MockGateway(), mapper, metrics,
                        rate, 3, INSERT_BATCH, campaign, Duration.ofSeconds(120), true);

                Instant expiry = Instant.now().plus(processingLimit).plusSeconds(3_600);
                long insertionStarted = System.nanoTime();
                for (int offset = 0; offset < total; offset += INSERT_BATCH) {
                    var messages = new ArrayList<NewMessage>(Math.min(INSERT_BATCH, total - offset));
                    for (int index = offset; index < Math.min(total, offset + INSERT_BATCH); index++) {
                        // Deliberately non-dialable identifiers: the mock never uses a network.
                        messages.add(new NewMessage(campaign, "synthetic-recipient-" + index,
                                TEMPLATE, "synthetic-consent-" + index, expiry));
                    }
                    assertEquals(messages.size(), store.enqueue(messages).size());
                }
                double insertionSeconds = elapsedSeconds(insertionStarted);
                assertEquals((long) total, jdbc.queryForObject("SELECT count(*) FROM messages", Long.class));

                var running = new AtomicBoolean(true);
                var processed = new AtomicInteger();
                var errors = new ConcurrentLinkedQueue<Throwable>();
                var ready = new CountDownLatch(WORKERS + 1);
                var start = new CountDownLatch(1);
                var executor = Executors.newVirtualThreadPerTaskExecutor();
                executor.submit(() -> {
                    ready.countDown();
                    try {
                        start.await();
                        while (running.get()) {
                            if (pipeline.dispatchOnce() == 0) Thread.sleep(Duration.ofMillis(10));
                        }
                    } catch (InterruptedException interrupted) {
                        if (running.get()) errors.add(interrupted);
                        Thread.currentThread().interrupt();
                    } catch (Throwable failure) {
                        errors.add(failure);
                    }
                });
                for (int worker = 0; worker < WORKERS; worker++) {
                    executor.submit(() -> {
                        ready.countDown();
                        try {
                            start.await();
                            while (running.get()) {
                                for (var delivery : queue.receive(1, Duration.ofMillis(100))) {
                                    pipeline.process(delivery);
                                    processed.incrementAndGet();
                                }
                            }
                        } catch (InterruptedException interrupted) {
                            if (running.get()) errors.add(interrupted);
                            Thread.currentThread().interrupt();
                        } catch (Throwable failure) {
                            errors.add(failure);
                        }
                    });
                }

                boolean completed = false;
                boolean stopped;
                double processingSeconds;
                long processingStarted = 0;
                try {
                    assertTrue(ready.await(10, TimeUnit.SECONDS), "Workers did not initialize");
                    processingStarted = System.nanoTime();
                    start.countDown();
                    while (System.nanoTime() - processingStarted < processingLimit.toNanos()) {
                        if (!errors.isEmpty()) break;
                        if (processed.get() >= total
                                && store.stats(campaign).getOrDefault("DELIVERED", 0L) == total
                                && counter(metrics, "messaging.outbox.published") >= total) {
                            completed = true;
                            break;
                        }
                        Thread.sleep(Duration.ofMillis(100));
                    }
                } finally {
                    processingSeconds = processingStarted == 0 ? 0 : elapsedSeconds(processingStarted);
                    running.set(false);
                    start.countDown();
                    executor.shutdownNow();
                    stopped = executor.awaitTermination(10, TimeUnit.SECONDS);
                }

                Map<String, Long> statuses = store.stats(campaign);
                long delivered = statuses.getOrDefault("DELIVERED", 0L);
                long stored = jdbc.queryForObject("SELECT count(*) FROM messages", Long.class);
                long repeatedAttempts = jdbc.queryForObject(
                        "SELECT count(*) FROM messages WHERE attempt_count > 1", Long.class);
                long missingAttempts = jdbc.queryForObject(
                        "SELECT count(*) FROM messages WHERE attempt_count = 0", Long.class);
                long unpublished = jdbc.queryForObject(
                        "SELECT count(*) FROM message_outbox WHERE status <> 'PUBLISHED'", Long.class);
                double processingErrors = counter(metrics, "messaging.processing.errors");
                double observedRate = processingSeconds > 0 ? delivered / processingSeconds : 0;
                double projectedPer24Hours = observedRate * 86_400;

                var report = new LinkedHashMap<String, Object>();
                report.put("recordedAt", Instant.now().toString());
                report.put("mode", "local queue + mock provider; no real SQS/Meta, not 24h soak");
                report.put("database", "embedded PostgreSQL with Flyway migrations");
                report.put("simulatedDelivery", true);
                report.put("requestedMessages", total);
                report.put("configuredMessagesPerSecond", rate);
                report.put("workers", WORKERS);
                report.put("enqueueBatchSize", INSERT_BATCH);
                report.put("processingTimeoutSeconds", processingLimit.toSeconds());
                report.put("insertionDurationSeconds", insertionSeconds);
                report.put("processingDurationSeconds", processingSeconds);
                report.put("observedMessagesPerSecond", observedRate);
                report.put("projectedMessagesPer24Hours", projectedPer24Hours);
                report.put("projectionExceedsOneMillion", projectedPer24Hours >= 1_000_000);
                report.put("completedWithinTimeout", completed);
                report.put("workersStopped", stopped);
                report.put("storedMessages", stored);
                report.put("statuses", statuses);
                report.put("processingErrors", processingErrors);
                report.put("backgroundErrors", errors.stream().map(Throwable::toString).toList());
                report.put("messagesWithRepeatedAttempts", repeatedAttempts);
                report.put("messagesWithoutAttempts", missingAttempts);
                report.put("unpublishedOutboxEntries", unpublished);
                Path reportPath = Path.of("reports", "capacity-local.json");
                Files.createDirectories(reportPath.getParent());
                mapper.writerWithDefaultPrettyPrinter().writeValue(reportPath.toFile(), report);

                boolean finished = completed;
                assertAll(
                        () -> assertTrue(finished, "Processing did not complete within " + timeoutSeconds
                                + " seconds; see " + reportPath),
                        () -> assertTrue(stopped, "Background tasks did not stop"),
                        () -> assertTrue(errors.isEmpty(), () -> "Background failures: " + errors),
                        () -> assertEquals((long) total, stored, "Messages were lost or duplicated"),
                        () -> assertEquals((long) total, delivered, "Not all simulated deliveries were persisted"),
                        () -> assertEquals((long) total, statuses.values().stream().mapToLong(Long::longValue).sum()),
                        () -> assertEquals(0L, repeatedAttempts, "Unexpected retries or duplicate submissions"),
                        () -> assertEquals(0L, missingAttempts, "Some messages were never submitted"),
                        () -> assertEquals(0L, unpublished, "Outbox publication was not completed"),
                        () -> assertEquals(0.0, processingErrors, "Pipeline recorded processing errors"),
                        () -> assertEquals(total, processed.get(), "Unexpected repeated queue processing")
                );
            }
        } finally {
            metrics.close();
        }
    }

    private static double elapsedSeconds(long startedNanos) {
        return (System.nanoTime() - startedNanos) / 1_000_000_000.0;
    }

    private static double counter(SimpleMeterRegistry metrics, String name) {
        var counter = metrics.find(name).counter();
        return counter == null ? 0 : counter.count();
    }
}
