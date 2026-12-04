package com.example.messaging.queue;

import java.time.Duration;
import java.util.List;
import java.util.UUID;

/**
 * At-least-once transport. The database owns logical-message deduplication.
 * Call acknowledge only after the processing outcome has been persisted.
 */
public interface MessageQueue {
    void publish(UUID messageId);

    /** Returns at most min(maximum, 10); the transport wait is capped at 20 seconds. */
    List<Delivery> receive(int maximum, Duration wait);

    void acknowledge(Delivery delivery);

    /** Changes the visibility of this receipt, without publishing another message. */
    void postpone(Delivery delivery, Duration delay);
}
