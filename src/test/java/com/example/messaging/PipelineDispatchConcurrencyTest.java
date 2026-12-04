package com.example.messaging;

import com.example.messaging.gateway.MockGateway;
import com.example.messaging.queue.Delivery;
import com.example.messaging.queue.MessageQueue;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.NewMessage;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;

import java.time.Duration;
import java.time.Instant;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;

import static org.junit.jupiter.api.Assertions.*;

class PipelineDispatchConcurrencyTest {
    @Test
    void publishesIndependentOutboxEntriesConcurrentlyAndPersistsOnlyAfterTransportReturns() throws Exception {
        var metrics = new SimpleMeterRegistry();
        try (EmbeddedPostgres postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "").start()) {
            var dataSource = postgres.getPostgresDatabase();
            Flyway.configure().dataSource(dataSource).load().migrate();
            var jdbc = new JdbcTemplate(dataSource);
            var mapper = new ObjectMapper();
            var store = new MessageStore(jdbc, mapper);
            var queue = new BarrierQueue();
            var pipeline = new Pipeline(store, queue, new MockGateway(), mapper, metrics,
                    50, 3, 2, "dispatcher-concurrency-test", Duration.ofMinutes(2), false);
            var expiry = Instant.now().plusSeconds(600);
            List<UUID> messageIds = store.enqueue(List.of(
                    new NewMessage("dispatch", "synthetic-a", "{}", "synthetic-consent", expiry),
                    new NewMessage("dispatch", "synthetic-b", "{}", "synthetic-consent", expiry)));

            var executor = Executors.newVirtualThreadPerTaskExecutor();
            try {
                var dispatch = executor.submit(pipeline::dispatchOnce);
                // Both sends must enter before either may return. This tests overlap,
                // rather than comparing elapsed time with an arbitrary speed target.
                assertTrue(queue.bothEntered.await(10, TimeUnit.SECONDS),
                        "The second publication did not start while the first was blocked");
                assertEquals(2, queue.maximumActive.get());
                assertEquals(0, queue.completed.size());
                assertEquals(0L, jdbc.queryForObject(
                        "SELECT count(*) FROM message_outbox WHERE status = 'PUBLISHED'", Long.class),
                        "The outbox must not be committed before transport success");
                assertFalse(dispatch.isDone(), "Dispatch must wait for every publication");

                queue.release.countDown();
                assertEquals(2, dispatch.get(10, TimeUnit.SECONDS));
                assertEquals(Set.copyOf(messageIds), queue.completed);
                assertEquals(2L, jdbc.queryForObject(
                        "SELECT count(*) FROM message_outbox WHERE status = 'PUBLISHED'", Long.class));
                assertEquals(2.0, metrics.get("messaging.outbox.published").counter().count());
            } finally {
                queue.release.countDown();
                executor.shutdownNow();
                assertTrue(executor.awaitTermination(10, TimeUnit.SECONDS), "Dispatcher did not stop");
            }
        } finally {
            metrics.close();
        }
    }

    private static final class BarrierQueue implements MessageQueue {
        private final CountDownLatch bothEntered = new CountDownLatch(2);
        private final CountDownLatch release = new CountDownLatch(1);
        private final AtomicInteger active = new AtomicInteger();
        private final AtomicInteger maximumActive = new AtomicInteger();
        private final Set<UUID> completed = ConcurrentHashMap.newKeySet();

        @Override
        public void publish(UUID messageId) {
            maximumActive.accumulateAndGet(active.incrementAndGet(), Math::max);
            bothEntered.countDown();
            try {
                if (!release.await(20, TimeUnit.SECONDS)) {
                    throw new IllegalStateException("Test did not release the simulated transport");
                }
                completed.add(messageId);
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                throw new IllegalStateException("Simulated transport interrupted", interrupted);
            } finally {
                active.decrementAndGet();
            }
        }

        @Override public List<Delivery> receive(int maximum, Duration wait) {
            throw new UnsupportedOperationException("This fake only publishes");
        }
        @Override public void acknowledge(Delivery delivery) {
            throw new UnsupportedOperationException("This fake only publishes");
        }
        @Override public void postpone(Delivery delivery, Duration delay) {
            throw new UnsupportedOperationException("This fake only publishes");
        }
    }
}
