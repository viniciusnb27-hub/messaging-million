package com.example.messaging.pilot;

import java.util.Objects;

/** A machine-readable rejection without disclosing the attempted recipient. */
public final class PilotRejectedException extends IllegalArgumentException {
    private final String code;

    public PilotRejectedException(String code) {
        super("Pilot request rejected");
        this.code = Objects.requireNonNull(code, "code");
    }

    public String code() {
        return code;
    }
}
