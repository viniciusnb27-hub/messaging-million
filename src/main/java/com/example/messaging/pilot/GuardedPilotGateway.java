package com.example.messaging.pilot;

import com.example.messaging.gateway.Outcome;
import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.gateway.SendResult;
import com.example.messaging.store.MessageStore;
import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import java.util.Objects;
import java.util.UUID;

/** Rechecks persisted identity and reserves a durable permit before any provider call. */
public final class GuardedPilotGateway implements ProviderGateway {
    private final ProviderGateway delegate;
    private final MessageStore store;
    private final ObjectMapper mapper;
    private final PilotPolicy policy;
    private final PilotBudget budget;

    public GuardedPilotGateway(ProviderGateway delegate, MessageStore store, ObjectMapper mapper,
                               PilotPolicy policy, PilotBudget budget) {
        this.delegate = Objects.requireNonNull(delegate, "delegate");
        this.store = Objects.requireNonNull(store, "store");
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        this.policy = Objects.requireNonNull(policy, "policy");
        this.budget = Objects.requireNonNull(budget, "budget");
        if (!policy.enabled()) throw new IllegalArgumentException("Pilot policy must be enabled");
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template) {
        return send(messageId, recipient, template, null);
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template, String senderId) {
        if (messageId == null) return rejected("PILOT_MESSAGE_NOT_FOUND");
        var found = store.get(messageId);
        if (found.isEmpty()) return rejected("PILOT_MESSAGE_NOT_FOUND");
        var message = found.get();
        final JsonNode persistedTemplate;
        try {
            persistedTemplate = mapper.readTree(message.templateJson());
        } catch (JsonProcessingException invalid) {
            return rejected("PILOT_INVALID_TEMPLATE");
        }
        if (!Objects.equals(recipient, message.recipient())
                || template == null || !template.equals(persistedTemplate)) {
            return rejected("PILOT_MESSAGE_MISMATCH");
        }
        String rejection = policy.rejectionCode(message.campaignId(), message.recipient(), persistedTemplate);
        if (rejection != null) return rejected(rejection);

        PilotBudget.Reservation reservation = budget.reserve(policy.campaignId(), policy.maxRequests());
        if (reservation == PilotBudget.Reservation.CONFIG_MISMATCH) {
            return rejected("PILOT_BUDGET_CONFIG_MISMATCH");
        }
        if (reservation == PilotBudget.Reservation.EXHAUSTED) {
            return rejected("PILOT_BUDGET_EXHAUSTED");
        }
        // A timeout/UNKNOWN, explicit retry, exception or process crash never
        // refunds a permit. Each later provider invocation needs another permit.
        // Send the private parsed copy that was checked above. A caller retaining
        // the mutable JsonNode cannot change the payload while the debit commits.
        return delegate.send(messageId, message.recipient(), persistedTemplate, message.senderId());
    }

    private static SendResult rejected(String code) {
        return new SendResult(Outcome.PERMANENT, null, code, null);
    }
}
