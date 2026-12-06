package com.example.messaging.gateway;

import com.example.messaging.sender.BmTokens;
import com.example.messaging.sender.SenderRegistry;
import com.example.messaging.sender.SenderRegistry.Sender;
import com.fasterxml.jackson.databind.JsonNode;
import java.time.Duration;
import java.util.Map;
import java.util.Objects;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

/**
 * Routes each message to the Meta phone number chosen at enqueue time, using the
 * System User token of the Business Manager that owns the number. Messages without a
 * sender use the default single-sender gateway (META_PHONE_NUMBER_ID), when configured.
 */
public final class MultiSenderMetaGateway implements ProviderGateway {
    /** Builds the per-number gateway; production uses https://graph.facebook.com only. */
    @FunctionalInterface
    public interface Factory {
        ProviderGateway create(String phoneNumberId, String accessToken, String messagePath);
    }

    private record Cached(Optional<Sender> sender, long loadedAtNanos) {}

    private static final long SENDER_CACHE_NANOS = Duration.ofSeconds(15).toNanos();

    private final SenderRegistry registry;
    private final BmTokens tokens;
    private final ProviderGateway defaultGateway;
    private final Factory factory;
    private final Map<String, ProviderGateway> gateways = new ConcurrentHashMap<>();
    private final Map<String, Cached> senders = new ConcurrentHashMap<>();

    public MultiSenderMetaGateway(SenderRegistry registry, BmTokens tokens,
                                  ProviderGateway defaultGateway, Factory factory) {
        this.registry = Objects.requireNonNull(registry, "registry");
        this.tokens = Objects.requireNonNull(tokens, "tokens");
        this.defaultGateway = defaultGateway;
        this.factory = Objects.requireNonNull(factory, "factory");
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template) {
        return send(messageId, recipient, template, null);
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template, String senderId) {
        if (senderId == null) {
            return defaultGateway == null
                    ? permanent("SENDER_REQUIRED")
                    : defaultGateway.send(messageId, recipient, template);
        }
        Optional<Sender> found = sender(senderId);
        if (found.isEmpty()) return permanent("SENDER_UNKNOWN");
        Sender sender = found.get();
        if (!sender.usable()) {
            // The pipeline defers paused senders before claiming; this is only a safety net.
            return new SendResult(Outcome.RETRYABLE, null, "SENDER_DISABLED", Duration.ofMinutes(10));
        }
        Optional<String> token = tokens.token(sender.bmKey());
        if (token.isEmpty()) return permanent("BM_TOKEN_MISSING");
        String key = sender.phoneNumberId() + '|' + sender.messagePath() + '|' + sender.bmKey()
                + '|' + Integer.toHexString(token.get().hashCode());
        ProviderGateway gateway = gateways.computeIfAbsent(key,
                ignored -> factory.create(sender.phoneNumberId(), token.get(), sender.messagePath()));
        return gateway.send(messageId, recipient, template);
    }

    private Optional<Sender> sender(String senderId) {
        long now = System.nanoTime();
        Cached cached = senders.get(senderId);
        if (cached != null && now - cached.loadedAtNanos() < SENDER_CACHE_NANOS) return cached.sender();
        Optional<Sender> loaded = registry.findSender(senderId);
        senders.put(senderId, new Cached(loaded, now));
        return loaded;
    }

    private static SendResult permanent(String code) {
        return new SendResult(Outcome.PERMANENT, null, code, null);
    }
}
