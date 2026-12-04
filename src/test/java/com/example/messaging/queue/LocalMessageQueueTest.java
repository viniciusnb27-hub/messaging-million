package com.example.messaging.queue;

import org.junit.jupiter.api.Test;

import java.time.Duration;
import java.util.HashSet;
import java.util.UUID;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicLong;

import static org.junit.jupiter.api.Assertions.*;

class LocalMessageQueueTest {
    private final AtomicLong now = new AtomicLong(1);
    private final LocalMessageQueue queue = new LocalMessageQueue(Duration.ofSeconds(120), now::get);

    @Test
    void redeliveryKeepsLogicalIdButChangesReceiptAndStaleAcknowledgementCannotDeleteIt() {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        Delivery first = queue.receive(1, Duration.ZERO).getFirst();
        assertTrue(queue.receive(1, Duration.ZERO).isEmpty());

        now.addAndGet(Duration.ofSeconds(120).toNanos());
        Delivery second = queue.receive(1, Duration.ZERO).getFirst();
        assertEquals(id, second.messageId());
        assertNotEquals(first.receipt(), second.receipt());

        queue.acknowledge(first);
        queue.postpone(second, Duration.ZERO);
        Delivery third = queue.receive(1, Duration.ZERO).getFirst();
        assertEquals(id, third.messageId());
        queue.acknowledge(second);
        queue.acknowledge(third);
        now.addAndGet(Duration.ofMinutes(10).toNanos());
        assertTrue(queue.receive(10, Duration.ZERO).isEmpty());
    }

    @Test
    void expiredReceiptCannotAcknowledgeBeforeRedeliveryIsPolled() {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        Delivery first = queue.receive(1, Duration.ZERO).getFirst();
        now.addAndGet(Duration.ofSeconds(121).toNanos());
        queue.acknowledge(first);
        assertEquals(id, queue.receive(1, Duration.ZERO).getFirst().messageId());
    }

    @Test
    void postponementChangesVisibilityWithoutAddingAnotherEnvelope() {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        Delivery first = queue.receive(1, Duration.ZERO).getFirst();
        queue.postpone(first, Duration.ofSeconds(5));
        now.addAndGet(Duration.ofSeconds(4).toNanos());
        assertTrue(queue.receive(10, Duration.ZERO).isEmpty());
        now.addAndGet(Duration.ofSeconds(1).toNanos());
        var redelivered = queue.receive(10, Duration.ZERO);
        assertEquals(1, redelivered.size());
        assertEquals(id, redelivered.getFirst().messageId());
    }

    @Test
    void duplicatePublicationsAreNotIncorrectlyDeduplicatedByTransport() {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        queue.publish(id);
        var deliveries = queue.receive(10, Duration.ZERO);
        assertEquals(2, deliveries.size());
        assertEquals(id, deliveries.getFirst().messageId());
        assertEquals(id, deliveries.getLast().messageId());
        assertNotEquals(deliveries.getFirst().receipt(), deliveries.getLast().receipt());
        queue.acknowledge(deliveries.getFirst());
        now.addAndGet(Duration.ofSeconds(120).toNanos());
        assertEquals(1, queue.receive(10, Duration.ZERO).size());
    }

    @Test
    void receiptsCannotAcknowledgeDifferentLogicalMessages() {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        Delivery delivery = queue.receive(1, Duration.ZERO).getFirst();
        queue.acknowledge(new Delivery(UUID.randomUUID(), delivery.receipt()));
        queue.postpone(delivery, Duration.ZERO);
        assertEquals(id, queue.receive(1, Duration.ZERO).getFirst().messageId());
    }

    @Test
    void concurrentPublishersDoNotLoseMessages() throws Exception {
        try (var executor = Executors.newVirtualThreadPerTaskExecutor()) {
            var futures = new java.util.ArrayList<java.util.concurrent.Future<?>>();
            for (int i = 0; i < 500; i++) {
                futures.add(executor.submit(() -> queue.publish(UUID.randomUUID())));
            }
            for (var future : futures) {
                future.get(2, TimeUnit.SECONDS);
            }
        }
        var logicalIds = new HashSet<UUID>();
        while (true) {
            var batch = queue.receive(100, Duration.ZERO);
            if (batch.isEmpty()) break;
            assertTrue(batch.size() <= 10);
            for (var delivery : batch) {
                assertTrue(logicalIds.add(delivery.messageId()));
                queue.acknowledge(delivery);
            }
        }
        assertEquals(500, logicalIds.size());
    }

    @Test
    void waitingReceiverIsWokenByPublication() throws Exception {
        var realQueue = new LocalMessageQueue();
        UUID id = UUID.randomUUID();
        try (var executor = Executors.newVirtualThreadPerTaskExecutor()) {
            var result = executor.submit(() -> realQueue.receive(1, Duration.ofSeconds(2)));
            realQueue.publish(id);
            assertEquals(id, result.get(1, TimeUnit.SECONDS).getFirst().messageId());
        }
    }

    @Test
    void rejectsInvalidConfigurationAndDurations() {
        assertThrows(IllegalArgumentException.class, () -> new LocalMessageQueue(Duration.ZERO));
        assertThrows(IllegalArgumentException.class, () -> queue.receive(0, Duration.ZERO));
        assertThrows(IllegalArgumentException.class,
                () -> queue.receive(1, Duration.ofSeconds(-1)));
        assertThrows(IllegalArgumentException.class,
                () -> queue.postpone(new Delivery(UUID.randomUUID(), "x"), Duration.ofHours(13)));
    }
}
