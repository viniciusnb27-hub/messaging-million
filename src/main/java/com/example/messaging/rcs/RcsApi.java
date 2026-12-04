package com.example.messaging.rcs;

import com.example.messaging.Api.Recipient;
import com.example.messaging.gateway.TwilioRcsWebhookSupport;
import com.example.messaging.gateway.WebhookEvent;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.NewMessage;
import com.fasterxml.jackson.databind.ObjectMapper;
import jakarta.servlet.http.HttpServletRequest;
import jakarta.validation.Valid;
import jakarta.validation.constraints.*;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.core.env.Environment;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DataSourceTransactionManager;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.server.ResponseStatusException;

import java.security.MessageDigest;
import java.sql.Timestamp;
import java.time.Instant;
import java.util.*;

@RestController
@ConditionalOnProperty(name = "messaging.mode", havingValue = RcsConfiguration.MODE)
public class RcsApi {
    private final MessageStore store;
    private final RcsPilot pilot;
    private final Environment environment;
    private final ObjectMapper mapper;
    private final JdbcTemplate jdbc;
    private final TransactionTemplate transactions;
    private final String callbackBase, authToken, accountSid, sender;

    public RcsApi(MessageStore store, RcsPilot pilot, Environment environment,
                  ObjectMapper mapper, JdbcTemplate jdbc) {
        this.store = store; this.pilot = pilot; this.environment = environment; this.mapper = mapper; this.jdbc = jdbc;
        this.transactions = new TransactionTemplate(new DataSourceTransactionManager(Objects.requireNonNull(jdbc.getDataSource())));
        callbackBase = RcsConfiguration.callbackBase(environment).toASCIIString();
        authToken = RcsConfiguration.required(environment, "messaging.rcs.auth-token");
        accountSid = RcsConfiguration.required(environment, "messaging.rcs.account-sid");
        sender = RcsConfiguration.required(environment, "messaging.rcs.sender");
    }

    public record Batch(@NotBlank @Size(max = 120) String campaignId,
                        @NotBlank @Size(max = 1600) String body,
                        @NotNull @Future Instant expiresAt,
                        @NotEmpty @Size(max = 500) List<@NotNull @Valid Recipient> recipients) {}

    @PostMapping("/v1/rcs/messages")
    @ResponseStatus(HttpStatus.ACCEPTED)
    public Map<String, Object> enqueue(@Valid @RequestBody Batch batch) {
        var payload = mapper.createObjectNode().put("channel", "rcs").put("body", batch.body());
        for (var recipient : batch.recipients()) {
            String rejection = pilot.rejectionCode(batch.campaignId(), recipient.phone(), payload);
            if (rejection != null) throw new ResponseStatusException(HttpStatus.BAD_REQUEST, rejection);
        }
        var items = batch.recipients().stream().map(recipient -> new NewMessage(batch.campaignId(),
                recipient.phone(), payload.toString(), recipient.consentReference(), batch.expiresAt())).toList();
        var ids = store.enqueue(items);
        return Map.of("mode", RcsConfiguration.MODE, "channel", "rcs", "requested", ids.size(), "messageIds", ids);
    }

    @GetMapping("/v1/rcs/runtime")
    public Map<String, Object> runtime() {
        var out = new LinkedHashMap<String, Object>();
        out.put("mode", RcsConfiguration.MODE); out.put("channel", "rcs");
        out.put("queueMode", environment.getRequiredProperty("messaging.queue-mode"));
        out.put("messagesPerSecond", environment.getRequiredProperty("messaging.rate", Integer.class));
        out.put("workers", environment.getRequiredProperty("messaging.workers", Integer.class));
        out.put("pilotEnabled", pilot.enabled()); out.put("pilotCampaignId", pilot.campaignId());
        out.put("pilotMaxRequests", pilot.maxRequests()); out.put("pilotUsedRequests", pilot.usedRequests());
        out.put("pilotAllowedRecipientsCount", pilot.allowedRecipientsCount());
        out.put("smsFallbackEnabled", false);
        return out;
    }

    @PostMapping(value = RcsConfiguration.CALLBACK_PATH, consumes = MediaType.APPLICATION_FORM_URLENCODED_VALUE)
    public Map<String, String> callback(@RequestBody byte[] body, HttpServletRequest request,
                                        @RequestHeader(name = "X-Twilio-Signature", required = false) String signature) {
        // Build the signed public URL from trusted configuration, never Host/Forwarded headers.
        String query = request.getQueryString();
        if (query == null || !query.matches("messageId=[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"))
            throw new ResponseStatusException(HttpStatus.BAD_REQUEST);
        UUID messageId = UUID.fromString(query.substring("messageId=".length()));
        Map<String, String> form = TwilioRcsWebhookSupport.parseForm(body);
        if (!TwilioRcsWebhookSupport.verifySignature(callbackBase + "?" + query, form, signature, authToken))
            throw new ResponseStatusException(HttpStatus.UNAUTHORIZED);
        if (!accountSid.equals(form.get("AccountSid")) || !sender.equals(form.get("From"))
                || (form.containsKey("ChannelPrefix") && !"rcs".equals(form.get("ChannelPrefix"))))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN);
        String providerId = form.get("MessageSid");
        if (!TwilioRcsWebhookSupport.isMessageSid(providerId)) throw new ResponseStatusException(HttpStatus.BAD_REQUEST);
        var message = store.get(messageId).orElseThrow(() -> new ResponseStatusException(HttpStatus.NOT_FOUND));
        final boolean isRcs;
        try { isRcs = RcsPilot.validPayload(mapper.readTree(message.templateJson())); }
        catch (Exception invalid) { throw new ResponseStatusException(HttpStatus.BAD_REQUEST); }
        if (!isRcs || message.attemptCount() < 1
                || (!message.recipient().equals(form.get("To")) && !("rcs:" + message.recipient()).equals(form.get("To")))
                || (message.providerId() != null && !message.providerId().equals(providerId)))
            throw new ResponseStatusException(HttpStatus.FORBIDDEN);
        String status = TwilioRcsWebhookSupport.canonicalStatus(form);
        if (status == null || "ACCEPTED".equals(status)) return Map.of("status", "ignored");
        String rawError = form.get("ErrorCode");
        String errorCode = rawError != null && rawError.matches("[0-9]{1,10}") ? "TWILIO_" + rawError : null;
        if (!"FAILED".equals(status)) errorCode = null;
        final String safeError = errorCode;
        String key = callbackKey(messageId, providerId, status, safeError);
        transactions.executeWithoutResult(transaction -> {
            // Twilio does not promise an occurrence timestamp in status callbacks.
            // Retain the FIRST receipt time for each logical event, so retries deduplicate.
            jdbc.update("INSERT INTO rcs_callback_receipts (event_key) VALUES (?) ON CONFLICT (event_key) DO NOTHING", key);
            Timestamp firstReceipt = jdbc.queryForObject("SELECT received_at FROM rcs_callback_receipts WHERE event_key = ?", Timestamp.class, key);
            store.webhook(new WebhookEvent(messageId, providerId, status, safeError, Objects.requireNonNull(firstReceipt).toInstant()));
        });
        return Map.of("status", "ok");
    }

    private String callbackKey(UUID messageId, String providerId, String status, String error) {
        try {
            byte[] identity = mapper.writeValueAsBytes(Arrays.asList(messageId.toString(), providerId, status, error));
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256").digest(identity));
        } catch (Exception unavailable) { throw new IllegalStateException("Cannot create RCS callback identity"); }
    }

    @ExceptionHandler(IllegalArgumentException.class)
    @ResponseStatus(HttpStatus.BAD_REQUEST)
    public Map<String, String> invalidInput() { return Map.of("error", "Invalid RCS request or conflicting campaign recipient"); }
}
