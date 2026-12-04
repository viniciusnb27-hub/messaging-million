package com.example.messaging.rcs;

import com.example.messaging.gateway.Outcome;
import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.gateway.SendResult;
import com.example.messaging.store.MessageStore;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.util.Objects;
import java.util.UUID;

/** Prevents another channel's backlog from becoming RCS and gates each live invocation. */
public final class GuardedRcsGateway implements ProviderGateway {
    private final ProviderGateway delegate;
    private final MessageStore store;
    private final ObjectMapper mapper;
    private final RcsPilot pilot;

    public GuardedRcsGateway(ProviderGateway delegate, MessageStore store, ObjectMapper mapper, RcsPilot pilot) {
        this.delegate = Objects.requireNonNull(delegate, "delegate");
        this.store = Objects.requireNonNull(store, "store");
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        this.pilot = Objects.requireNonNull(pilot, "pilot");
        if (!pilot.active()) throw new IllegalArgumentException("RCS gateway requires twilio-rcs mode");
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode payload) {
        if (messageId == null) return rejected("RCS_MESSAGE_NOT_FOUND");
        var found = store.get(messageId);
        if (found.isEmpty()) return rejected("RCS_MESSAGE_NOT_FOUND");
        var message = found.get();
        final JsonNode persisted;
        try {
            persisted = mapper.readTree(message.templateJson());
        } catch (JsonProcessingException invalidJson) {
            return rejected("RCS_INVALID_PAYLOAD");
        }
        if (!Objects.equals(recipient, message.recipient()) || payload == null || !payload.equals(persisted)) {
            return rejected("RCS_MESSAGE_MISMATCH");
        }
        String rejection = pilot.rejectionCode(message.campaignId(), message.recipient(), persisted);
        if (rejection != null) return rejected(rejection);
        switch (pilot.reserve()) {
            case CONFIG_MISMATCH -> { return rejected("RCS_PILOT_CONFIG_MISMATCH"); }
            case EXHAUSTED -> { return rejected("RCS_PILOT_BUDGET_EXHAUSTED"); }
            case RESERVED -> { }
        }
        // The private parsed copy cannot be changed by a caller retaining its input node.
        // Exceptions, UNKNOWN and future retries retain this committed debit.
        return delegate.send(messageId, message.recipient(), persisted);
    }

    private static SendResult rejected(String code) {
        return new SendResult(Outcome.PERMANENT, null, code, null);
    }
}
