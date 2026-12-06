package com.example.messaging.sender;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

/**
 * System User tokens, one per Business Manager, from META_BM_TOKENS:
 * a JSON object such as {"yatta":"EAAG...","mobimedical":"EAAG..."}.
 * Tokens are kept in memory only and never written to the database or logs.
 */
public final class BmTokens {
    private final Map<String, String> tokens;

    private BmTokens(Map<String, String> tokens) {
        this.tokens = Map.copyOf(tokens);
    }

    public static BmTokens empty() {
        return new BmTokens(Map.of());
    }

    public static BmTokens parse(ObjectMapper mapper, String json) {
        if (json == null || json.isBlank()) return empty();
        final JsonNode tree;
        try {
            tree = mapper.readTree(json);
        } catch (Exception invalid) {
            // Never echo the value: it contains secrets.
            throw new IllegalArgumentException("META_BM_TOKENS must be a JSON object of bm_key to token");
        }
        if (tree == null || !tree.isObject()) {
            throw new IllegalArgumentException("META_BM_TOKENS must be a JSON object of bm_key to token");
        }
        Map<String, String> parsed = new LinkedHashMap<>();
        var fields = tree.fields();
        while (fields.hasNext()) {
            var field = fields.next();
            String key = field.getKey();
            String token = field.getValue().isTextual() ? field.getValue().asText() : "";
            if (!SenderRegistry.BM_KEY.matcher(key).matches()) {
                throw new IllegalArgumentException("META_BM_TOKENS has an invalid bm_key");
            }
            if (token.isBlank() || token.indexOf('\r') >= 0 || token.indexOf('\n') >= 0
                    || token.indexOf(' ') >= 0) {
                throw new IllegalArgumentException("META_BM_TOKENS has an empty or malformed token for " + key);
            }
            parsed.put(key, token);
        }
        return new BmTokens(parsed);
    }

    public Optional<String> token(String bmKey) {
        return Optional.ofNullable(tokens.get(bmKey));
    }

    public Set<String> keys() {
        return tokens.keySet();
    }

    public boolean isEmpty() {
        return tokens.isEmpty();
    }

    @Override
    public String toString() {
        return "BmTokens" + tokens.keySet();
    }
}
