package com.example.messaging.queue;

import java.time.Duration;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.TreeSet;
import java.util.UUID;
import java.util.concurrent.locks.Condition;
import java.util.concurrent.locks.ReentrantLock;
import java.util.function.LongSupplier;

/**
 * In-memory development transport with receipts and visibility expiration.
 * Contents are lost on restart and are not shared across application instances.
 * It must never be used for production or as evidence of SQS capacity.
 */
public final class LocalMessageQueue implements MessageQueue {
    private static final Duration MAX_VISIBILITY = Duration.ofHours(12);
    private static final Duration MAX_WAIT = Duration.ofSeconds(20);

    private final long visibilityNanos;
    private final LongSupplier nanoTime;
    private final ReentrantLock lock = new ReentrantLock();
    private final Condition changed = lock.newCondition();
    private final Map<UUID, Envelope> envelopes = new HashMap<>();
    private final Map<String, Envelope> receipts = new HashMap<>();
    private final TreeSet<Scheduled> schedule = new TreeSet<>(Comparator
            .comparingLong(Scheduled::availableAt).thenComparingLong(Scheduled::sequence));
    private long nextSequence;

    public LocalMessageQueue() {
        this(Duration.ofSeconds(120));
    }

    public LocalMessageQueue(Duration visibilityTimeout) {
        this(visibilityTimeout, System::nanoTime);
    }

    // A monotonic clock lets unit tests advance visibility without sleeping.
    LocalMessageQueue(Duration visibilityTimeout, LongSupplier nanoTime) {
        validateDuration(visibilityTimeout, false, MAX_VISIBILITY, "visibilityTimeout");
        this.visibilityNanos = visibilityTimeout.toNanos();
        this.nanoTime = Objects.requireNonNull(nanoTime, "nanoTime");
    }

    @Override
    public void publish(UUID messageId) {
        Objects.requireNonNull(messageId, "messageId");
        lock.lock();
        try {
            Envelope envelope = new Envelope(UUID.randomUUID(), messageId);
            envelopes.put(envelope.envelopeId, envelope);
            reschedule(envelope, nanoTime.getAsLong());
        } finally {
            lock.unlock();
        }
    }

    @Override
    public List<Delivery> receive(int maximum, Duration wait) {
        if (maximum < 1) {
            throw new IllegalArgumentException("maximum must be positive");
        }
        Objects.requireNonNull(wait, "wait");
        if (wait.isNegative()) {
            throw new IllegalArgumentException("wait must not be negative");
        }
        int batchSize = Math.min(maximum, 10);
        long waitNanos = wait.compareTo(MAX_WAIT) > 0 ? MAX_WAIT.toNanos() : wait.toNanos();
        long realDeadline = System.nanoTime() + waitNanos;
        lock.lock();
        try {
            while (true) {
                long now = nanoTime.getAsLong();
                List<Delivery> result = new ArrayList<>(batchSize);
                while (!schedule.isEmpty() && result.size() < batchSize
                        && schedule.first().availableAt <= now) {
                    Scheduled due = schedule.pollFirst();
                    Envelope envelope = envelopes.get(due.envelopeId);
                    if (envelope == null) {
                        continue;
                    }
                    if (envelope.receipt != null) {
                        receipts.remove(envelope.receipt);
                    }
                    envelope.receipt = UUID.randomUUID().toString();
                    receipts.put(envelope.receipt, envelope);
                    reschedule(envelope, now + visibilityNanos);
                    result.add(new Delivery(envelope.messageId, envelope.receipt));
                }
                if (!result.isEmpty()) {
                    return List.copyOf(result);
                }
                long remaining = realDeadline - System.nanoTime();
                if (remaining <= 0) {
                    return List.of();
                }
                long nextDue = schedule.isEmpty() ? remaining
                        : Math.max(1, schedule.first().availableAt - now);
                try {
                    changed.awaitNanos(Math.min(remaining, nextDue));
                } catch (InterruptedException interrupted) {
                    Thread.currentThread().interrupt();
                    return List.of();
                }
            }
        } finally {
            lock.unlock();
        }
    }

    @Override
    public void acknowledge(Delivery delivery) {
        Objects.requireNonNull(delivery, "delivery");
        lock.lock();
        try {
            Envelope envelope = current(delivery);
            if (envelope == null) {
                return; // An expired receipt cannot acknowledge a later delivery.
            }
            receipts.remove(envelope.receipt);
            envelopes.remove(envelope.envelopeId);
            schedule.remove(envelope.scheduled);
            changed.signalAll();
        } finally {
            lock.unlock();
        }
    }

    @Override
    public void postpone(Delivery delivery, Duration delay) {
        Objects.requireNonNull(delivery, "delivery");
        validateDuration(delay, true, MAX_VISIBILITY, "delay");
        lock.lock();
        try {
            Envelope envelope = current(delivery);
            if (envelope != null) {
                reschedule(envelope, nanoTime.getAsLong() + delay.toNanos());
            }
        } finally {
            lock.unlock();
        }
    }

    private Envelope current(Delivery delivery) {
        Envelope envelope = receipts.get(delivery.receipt());
        if (envelope == null || !envelope.messageId.equals(delivery.messageId())) {
            return null;
        }
        // Match SQS receipt expiry even if no other consumer has polled yet.
        return envelope.scheduled.availableAt > nanoTime.getAsLong() ? envelope : null;
    }

    private void reschedule(Envelope envelope, long at) {
        if (envelope.scheduled != null) {
            schedule.remove(envelope.scheduled);
        }
        envelope.scheduled = new Scheduled(at, nextSequence++, envelope.envelopeId);
        schedule.add(envelope.scheduled);
        changed.signalAll();
    }

    private static void validateDuration(Duration duration, boolean allowZero,
                                         Duration maximum, String name) {
        Objects.requireNonNull(duration, name);
        if (duration.isNegative() || (!allowZero && duration.isZero())
                || duration.compareTo(maximum) > 0) {
            throw new IllegalArgumentException(name + " must be "
                    + (allowZero ? "non-negative" : "positive") + " and at most " + maximum);
        }
    }

    private static final class Envelope {
        final UUID envelopeId;
        final UUID messageId;
        String receipt;
        Scheduled scheduled;

        Envelope(UUID envelopeId, UUID messageId) {
            this.envelopeId = envelopeId;
            this.messageId = messageId;
        }
    }

    private record Scheduled(long availableAt, long sequence, UUID envelopeId) { }
}
