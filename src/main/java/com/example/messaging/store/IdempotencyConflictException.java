package com.example.messaging.store;

/** An existing campaign/recipient key was reused with different immutable message content. */
public final class IdempotencyConflictException extends IllegalArgumentException {
    public IdempotencyConflictException() {
        super("Conflicting duplicate campaign and recipient");
    }
}
