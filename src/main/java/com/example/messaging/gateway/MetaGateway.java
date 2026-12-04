package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.net.http.HttpTimeoutException;
import java.time.Duration;
import java.time.Instant;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.Objects;
import java.util.Set;
import java.util.UUID;

/** Direct Graph API adapter. No retry loop, no redirect, and no live sending by default. */
public final class MetaGateway implements ProviderGateway {
    private static final Set<String> REJECTED_RATE_LIMIT_CODES = Set.of("130429", "131056");
    private final ObjectMapper mapper;
    private final URI endpoint;
    private final String accessToken;
    private final Duration requestTimeout;
    private final HttpClient client;

    /** Version and route are mandatory configuration; no assumed current API version. */
    public MetaGateway(ObjectMapper mapper, URI graphBaseUri, String apiVersion,
                       String phoneNumberId, String accessToken, String messagePath,
                       Duration requestTimeout) {
        this(mapper, graphBaseUri, apiVersion, phoneNumberId, accessToken,
                messagePath, requestTimeout, false);
    }

    private MetaGateway(ObjectMapper mapper, URI graphBaseUri, String apiVersion,
                        String phoneNumberId, String accessToken, String messagePath,
                        Duration requestTimeout, boolean localTest) {
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        validateBaseUri(graphBaseUri, localTest);
        if (apiVersion == null || !apiVersion.matches("v[0-9]+\\.[0-9]+")) {
            throw new IllegalArgumentException("An explicit Meta API version such as vN.N is required");
        }
        if (phoneNumberId == null || !phoneNumberId.matches("[0-9]{1,30}")) {
            throw new IllegalArgumentException("A numeric Meta phone_number_id is required");
        }
        if (!"/messages".equals(messagePath) && !"/marketing_messages".equals(messagePath)) {
            throw new IllegalArgumentException("Message path must be /messages or /marketing_messages");
        }
        if (accessToken == null || accessToken.isBlank()
                || accessToken.indexOf('\r') >= 0 || accessToken.indexOf('\n') >= 0) {
            throw new IllegalArgumentException("A valid Meta access token is required");
        }
        if (requestTimeout == null || requestTimeout.isNegative() || requestTimeout.isZero()) {
            throw new IllegalArgumentException("A positive request timeout is required");
        }
        this.endpoint = graphBaseUri.resolve("/" + apiVersion + "/" + phoneNumberId + messagePath);
        this.accessToken = accessToken;
        this.requestTimeout = requestTimeout;
        this.client = HttpClient.newBuilder()
                .connectTimeout(requestTimeout)
                .followRedirects(HttpClient.Redirect.NEVER)
                .version(HttpClient.Version.HTTP_1_1)
                .build();
    }

    /** Package-private seam; production constructors never permit cleartext or non-Meta hosts. */
    static MetaGateway localTestGateway(ObjectMapper mapper, URI baseUri, String apiVersion,
                                       String phoneNumberId, String token, String path,
                                       Duration requestTimeout) {
        return new MetaGateway(mapper, baseUri, apiVersion, phoneNumberId, token,
                path, requestTimeout, true);
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template) {
        if (messageId == null || recipient == null || !recipient.matches("\\+[1-9][0-9]{1,14}")
                || template == null || !template.isObject()
                || template.path("name").asText("").isBlank()
                || template.path("language").path("code").asText("").isBlank()) {
            return new SendResult(Outcome.PERMANENT, null, "INVALID_REQUEST", null);
        }
        ObjectNode payload = mapper.createObjectNode();
        payload.put("messaging_product", "whatsapp");
        payload.put("recipient_type", "individual");
        payload.put("to", recipient.substring(1));
        payload.put("type", "template");
        payload.set("template", template.deepCopy());
        payload.put("biz_opaque_callback_data", messageId.toString());
        final byte[] bytes;
        try {
            bytes = mapper.writeValueAsBytes(payload);
        } catch (IOException serializationFailure) {
            return new SendResult(Outcome.PERMANENT, null, "INVALID_REQUEST", null);
        }
        HttpRequest request = HttpRequest.newBuilder(endpoint)
                .timeout(requestTimeout)
                .header("Authorization", "Bearer " + accessToken)
                .header("Content-Type", "application/json")
                .header("Accept", "application/json")
                .POST(HttpRequest.BodyPublishers.ofByteArray(bytes))
                .build();
        try {
            // Exactly one application-level attempt. POST retry is never performed here.
            HttpResponse<byte[]> response = client.send(request, HttpResponse.BodyHandlers.ofByteArray());
            return classify(response);
        } catch (HttpTimeoutException timeout) {
            return new SendResult(Outcome.UNKNOWN, null, "TRANSPORT_TIMEOUT", null);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            return new SendResult(Outcome.UNKNOWN, null, "TRANSPORT_INTERRUPTED", null);
        } catch (IOException networkFailure) {
            return new SendResult(Outcome.UNKNOWN, null, "TRANSPORT_IO", null);
        }
    }

    private SendResult classify(HttpResponse<byte[]> response) {
        JsonNode json;
        try {
            json = mapper.readTree(response.body());
        } catch (IOException malformedResponse) {
            json = null;
        }
        int httpStatus = response.statusCode();
        JsonNode error = json == null ? mapper.missingNode() : json.path("error");
        String code = error.path("code").asText("HTTP_" + httpStatus);
        if (code.isBlank()) {
            code = "HTTP_" + httpStatus;
        }
        if (httpStatus >= 200 && httpStatus < 300) {
            String id = json == null ? "" : json.path("messages").path(0).path("id").asText("");
            if (id.isBlank() || error.isObject()) {
                return new SendResult(Outcome.UNKNOWN, null, "INVALID_ACCEPTANCE_RESPONSE", null);
            }
            return new SendResult(Outcome.ACCEPTED, id, null, null);
        }
        // A timeout or server failure might have occurred after the provider accepted the POST.
        if (httpStatus >= 500 || httpStatus == 408) {
            return new SendResult(Outcome.UNKNOWN, null, code, null);
        }
        if (httpStatus == 429 || (httpStatus >= 400 && httpStatus < 500 && error.isObject()
                && (error.path("is_transient").asBoolean(false)
                || REJECTED_RATE_LIMIT_CODES.contains(code)))) {
            return new SendResult(Outcome.RETRYABLE, null, code, retryAfter(response));
        }
        if (httpStatus >= 400 && httpStatus < 500) {
            return new SendResult(Outcome.PERMANENT, null, code, null);
        }
        return new SendResult(Outcome.UNKNOWN, null, code, null);
    }

    private static Duration retryAfter(HttpResponse<?> response) {
        String value = response.headers().firstValue("Retry-After").orElse(null);
        if (value == null) {
            return null;
        }
        try {
            long seconds = Long.parseLong(value.trim());
            return seconds < 0 ? null : Duration.ofSeconds(seconds);
        } catch (NumberFormatException notSeconds) {
            try {
                Instant target = ZonedDateTime.parse(value, DateTimeFormatter.RFC_1123_DATE_TIME).toInstant();
                Duration delay = Duration.between(Instant.now(), target);
                return delay.isNegative() ? Duration.ZERO : delay;
            } catch (DateTimeParseException invalidDate) {
                return null;
            }
        }
    }

    private static void validateBaseUri(URI uri, boolean localTest) {
        if (uri == null || uri.getUserInfo() != null || uri.getQuery() != null
                || uri.getFragment() != null || (uri.getPath() != null
                && !uri.getPath().isEmpty() && !"/".equals(uri.getPath()))) {
            throw new IllegalArgumentException("Graph base URI must be an origin without credentials or a path");
        }
        if (localTest) {
            if (!"http".equals(uri.getScheme()) || !"127.0.0.1".equals(uri.getHost())
                    || uri.getPort() < 1) {
                throw new IllegalArgumentException("Test transport requires an explicit loopback HTTP origin");
            }
        } else if (!"https".equals(uri.getScheme()) || !"graph.facebook.com".equals(uri.getHost())
                || (uri.getPort() != -1 && uri.getPort() != 443)) {
            throw new IllegalArgumentException("Live transport requires https://graph.facebook.com");
        }
    }
}
