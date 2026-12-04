package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.io.IOException;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.net.http.HttpTimeoutException;
import java.nio.CharBuffer;
import java.nio.charset.CharacterCodingException;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.time.ZonedDateTime;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.Base64;
import java.util.Objects;
import java.util.UUID;

/** Text-only RCS transport. One submission attempt, no redirects or SMS fallback. */
public final class TwilioRcsGateway implements ProviderGateway {
    private final ObjectMapper mapper;
    private final URI endpoint;
    private final String authorization;
    private final String sender;
    private final URI callbackBaseUri;
    private final Duration requestTimeout;
    private final HttpClient client;

    public TwilioRcsGateway(ObjectMapper mapper, URI apiBaseUri, String accountSid,
                            String authToken, String sender, URI callbackBaseUri,
                            Duration requestTimeout) {
        this(mapper, apiBaseUri, accountSid, authToken, sender, callbackBaseUri,
                requestTimeout, false);
    }

    private TwilioRcsGateway(ObjectMapper mapper, URI apiBaseUri, String accountSid,
                             String authToken, String sender, URI callbackBaseUri,
                             Duration requestTimeout, boolean localTest) {
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        validateBaseUri(apiBaseUri, localTest);
        if (accountSid == null || !accountSid.matches("AC[0-9a-fA-F]{32}")) {
            throw new IllegalArgumentException("A Twilio Account SID is required");
        }
        if (authToken == null || authToken.isBlank() || authToken.length() > 512
                || authToken.chars().anyMatch(c -> c < 33 || c > 126)) {
            throw new IllegalArgumentException("A valid Twilio Auth Token is required");
        }
        // Copy the Sender ID from Twilio Console, including its channel prefix.
        if (sender == null || !sender.matches("rcs:[A-Za-z0-9][A-Za-z0-9._-]{0,255}")) {
            throw new IllegalArgumentException("An explicit rcs: sender ID is required");
        }
        validateCallbackUri(callbackBaseUri);
        if (requestTimeout == null || requestTimeout.isNegative() || requestTimeout.isZero()) {
            throw new IllegalArgumentException("A positive request timeout is required");
        }
        this.endpoint = apiBaseUri.resolve("/2010-04-01/Accounts/" + accountSid + "/Messages.json");
        this.authorization = "Basic " + Base64.getEncoder().encodeToString(
                (accountSid + ":" + authToken).getBytes(StandardCharsets.UTF_8));
        this.sender = sender;
        this.callbackBaseUri = callbackBaseUri;
        this.requestTimeout = requestTimeout;
        this.client = HttpClient.newBuilder()
                .connectTimeout(requestTimeout)
                .followRedirects(HttpClient.Redirect.NEVER)
                .version(HttpClient.Version.HTTP_1_1)
                .build();
    }

    /** Test-only seam; public construction always restricts credentials to Twilio HTTPS. */
    static TwilioRcsGateway localTestGateway(ObjectMapper mapper, URI baseUri, String accountSid,
                                             String authToken, String sender, URI callbackBaseUri,
                                             Duration requestTimeout) {
        return new TwilioRcsGateway(mapper, baseUri, accountSid, authToken, sender,
                callbackBaseUri, requestTimeout, true);
    }

    @Override
    public SendResult send(UUID messageId, String recipient, JsonNode template) {
        if (messageId == null || recipient == null || !recipient.matches("\\+[1-9][0-9]{1,14}")
                || template == null || !template.isObject() || template.size() != 2
                || !template.path("channel").isTextual()
                || !"rcs".equals(template.path("channel").textValue())
                || !template.path("body").isTextual()) {
            return new SendResult(Outcome.PERMANENT, null, "TWILIO_INVALID_REQUEST", null);
        }
        String body = template.path("body").textValue();
        if (body.isBlank() || body.length() > 1600 || !validUnicode(body)) {
            return new SendResult(Outcome.PERMANENT, null, "TWILIO_INVALID_REQUEST", null);
        }
        String callback = callbackBaseUri.toASCIIString() + "?messageId=" + messageId;
        String form = "From=" + encode(sender)
                + "&To=" + encode("rcs:" + recipient)
                + "&Body=" + encode(body)
                + "&StatusCallback=" + encode(callback);
        HttpRequest request = HttpRequest.newBuilder(endpoint)
                .timeout(requestTimeout)
                .header("Authorization", authorization)
                .header("Content-Type", "application/x-www-form-urlencoded; charset=UTF-8")
                .header("Accept", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(form, StandardCharsets.UTF_8))
                .build();
        try {
            // No application-level POST retry: ambiguous outcomes require reconciliation.
            return classify(client.send(request, HttpResponse.BodyHandlers.ofByteArray()));
        } catch (HttpTimeoutException timeout) {
            return new SendResult(Outcome.UNKNOWN, null, "TWILIO_TRANSPORT_TIMEOUT", null);
        } catch (InterruptedException interrupted) {
            Thread.currentThread().interrupt();
            return new SendResult(Outcome.UNKNOWN, null, "TWILIO_TRANSPORT_INTERRUPTED", null);
        } catch (IOException networkFailure) {
            return new SendResult(Outcome.UNKNOWN, null, "TWILIO_TRANSPORT_IO", null);
        }
    }

    private SendResult classify(HttpResponse<byte[]> response) {
        JsonNode json;
        try {
            json = mapper.readTree(response.body());
        } catch (IOException malformedResponse) {
            json = null;
        }
        int status = response.statusCode();
        if (status >= 200 && status < 300) {
            String sid = json == null ? null : json.path("sid").asText(null);
            if (!TwilioRcsWebhookSupport.isMessageSid(sid)
                    || (json != null && json.hasNonNull("error_code"))
                    || (json != null && json.hasNonNull("code"))) {
                return new SendResult(Outcome.UNKNOWN, null, "TWILIO_INVALID_ACCEPTANCE_RESPONSE", null);
            }
            return new SendResult(Outcome.ACCEPTED, sid, null, null);
        }
        String code = json == null ? "" : json.path("code").asText("");
        String errorCode = code.matches("[0-9]{1,10}") ? "TWILIO_" + code : "TWILIO_HTTP_" + status;
        if (status == 429) {
            return new SendResult(Outcome.RETRYABLE, null, errorCode, retryAfter(response));
        }
        if (status >= 400 && status < 500 && status != 408) {
            return new SendResult(Outcome.PERMANENT, null, errorCode, null);
        }
        return new SendResult(Outcome.UNKNOWN, null, errorCode, null);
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

    private static String encode(String value) {
        return URLEncoder.encode(value, StandardCharsets.UTF_8);
    }

    private static boolean validUnicode(String value) {
        try {
            StandardCharsets.UTF_8.newEncoder().encode(CharBuffer.wrap(value));
            return true;
        } catch (CharacterCodingException invalidSurrogate) {
            return false;
        }
    }

    private static void validateBaseUri(URI uri, boolean localTest) {
        if (uri == null || uri.getUserInfo() != null || uri.getQuery() != null
                || uri.getFragment() != null || (uri.getPath() != null
                && !uri.getPath().isEmpty() && !"/".equals(uri.getPath()))) {
            throw new IllegalArgumentException("Twilio API base URI must be an origin without credentials or a path");
        }
        if (localTest) {
            if (!"http".equals(uri.getScheme()) || !"127.0.0.1".equals(uri.getHost())
                    || uri.getPort() < 1) {
                throw new IllegalArgumentException("Test transport requires an explicit loopback HTTP origin");
            }
        } else if (!"https".equals(uri.getScheme()) || !"api.twilio.com".equals(uri.getHost())
                || (uri.getPort() != -1 && uri.getPort() != 443)) {
            throw new IllegalArgumentException("Live transport requires https://api.twilio.com");
        }
    }

    private static void validateCallbackUri(URI uri) {
        if (uri == null || !"https".equals(uri.getScheme()) || uri.getHost() == null
                || uri.getUserInfo() != null || uri.getRawQuery() != null || uri.getFragment() != null
                || !"/webhooks/twilio/rcs".equals(uri.getRawPath())) {
            throw new IllegalArgumentException("Callback must be a public HTTPS /webhooks/twilio/rcs URL without query or credentials");
        }
    }
}
