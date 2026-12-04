package com.example.messaging.rcs;

import com.example.messaging.ApiAuthentication;
import com.example.messaging.store.MessageStore;
import com.example.messaging.store.NewMessage;
import com.example.messaging.store.StoredMessage;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;
import io.zonky.test.db.postgres.embedded.EmbeddedPostgres;
import org.flywaydb.core.Flyway;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.http.MediaType;
import org.springframework.http.converter.ByteArrayHttpMessageConverter;
import org.springframework.http.converter.json.MappingJackson2HttpMessageConverter;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.test.web.servlet.MockMvc;
import org.springframework.test.web.servlet.request.MockHttpServletRequestBuilder;
import org.springframework.test.web.servlet.setup.MockMvcBuilders;

import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import javax.sql.DataSource;
import java.net.URLEncoder;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.UUID;
import java.util.stream.Collectors;

import static org.junit.jupiter.api.Assertions.*;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.get;
import static org.springframework.test.web.servlet.request.MockMvcRequestBuilders.post;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.jsonPath;
import static org.springframework.test.web.servlet.result.MockMvcResultMatchers.status;

/** Real SQL, validation and authentication; form signatures are computed independently of production code. */
class RcsApiTest {
    private static final String CAMPAIGN = "rcs-api-test";
    private static final String PHONE = "+12025550101";
    private static final String SECOND_PHONE = "+12025550102";
    private static final String OTHER_PHONE = "+12025550103";
    private static final String BODY = "Teste RCS autorizado: olá + & promoção.";
    private static final String API_KEY = "rcs-api-test-key-that-is-at-least-32-characters";
    private static final String ACCOUNT = "AC" + "1".repeat(32);
    private static final String AUTH_TOKEN = "test-primary-token-never-used-on-network";
    private static final String SENDER = "rcs:test-brand";
    private static final String SID = "SM" + "2".repeat(32);
    private static final String OTHER_SID = "SM" + "3".repeat(32);
    private static final String CALLBACK = "https://callbacks.example.test/webhooks/twilio/rcs";
    private static final String CALLBACK_PATH = "/webhooks/twilio/rcs";
    private static EmbeddedPostgres postgres;
    private static DataSource dataSource;
    private final ObjectMapper mapper = new ObjectMapper().findAndRegisterModules();
    private JdbcTemplate jdbc;
    private MessageStore store;
    private RcsPilot pilot;
    private MockMvc mvc;

    @BeforeAll
    static void startPostgres() throws Exception {
        postgres = EmbeddedPostgres.builder().setPort(0)
                .setServerConfig("unix_socket_directories", "").start();
        dataSource = postgres.getPostgresDatabase();
        Flyway.configure().dataSource(dataSource).load().migrate();
    }

    @AfterAll
    static void stopPostgres() throws Exception {
        if (postgres != null) postgres.close();
    }

    @BeforeEach
    void reset() {
        jdbc = new JdbcTemplate(dataSource);
        jdbc.execute("TRUNCATE rcs_pilot_budgets, rcs_callback_receipts, message_webhook_inbox, "
                + "message_webhook_events, message_outbox, messages, message_rate_limits CASCADE");
        store = new MessageStore(jdbc, mapper);
        var environment = new MockEnvironment()
                .withProperty("messaging.mode", "twilio-rcs")
                .withProperty("messaging.api-key", API_KEY)
                .withProperty("messaging.queue-mode", "sqs")
                .withProperty("messaging.rate", "1")
                .withProperty("messaging.workers", "1")
                .withProperty("messaging.rcs.account-sid", ACCOUNT)
                .withProperty("messaging.rcs.auth-token", AUTH_TOKEN)
                .withProperty("messaging.rcs.sender", SENDER)
                .withProperty("messaging.rcs.status-callback-url", CALLBACK)
                .withProperty("messaging.rcs.pilot.campaign-id", CAMPAIGN)
                .withProperty("messaging.rcs.pilot.recipients", PHONE + "," + SECOND_PHONE)
                .withProperty("messaging.rcs.pilot.body", BODY)
                .withProperty("messaging.rcs.pilot.max-requests", "3");
        pilot = new RcsPilot(jdbc, environment, mapper);
        pilot.initialize();
        mvc = MockMvcBuilders.standaloneSetup(new RcsApi(store, pilot, environment, mapper, jdbc))
                .addFilters(new ApiAuthentication(environment))
                .setMessageConverters(new ByteArrayHttpMessageConverter(),
                        new MappingJackson2HttpMessageConverter(mapper))
                .build();
    }

    @Test
    void authorizedBatchIsPersistedAndIdempotentWithoutSpendingProviderBudget() throws Exception {
        ObjectNode batch = batch(PHONE, SECOND_PHONE);
        JsonNode first = mapper.readTree(mvc.perform(enqueueRequest(batch))
                .andExpect(status().isAccepted())
                .andExpect(jsonPath("$.mode").value("twilio-rcs"))
                .andExpect(jsonPath("$.channel").value("rcs"))
                .andExpect(jsonPath("$.requested").value(2))
                .andReturn().getResponse().getContentAsByteArray());
        JsonNode second = mapper.readTree(mvc.perform(enqueueRequest(batch))
                .andExpect(status().isAccepted()).andReturn().getResponse().getContentAsByteArray());

        assertEquals(first.get("messageIds"), second.get("messageIds"));
        assertEquals(2L, count("messages"));
        assertEquals(2L, count("message_outbox"));
        assertEquals(0, pilot.usedRequests());
        StoredMessage persisted = store.get(UUID.fromString(first.at("/messageIds/0").asText())).orElseThrow();
        assertEquals(PHONE, persisted.recipient());
        assertEquals("PENDING", persisted.status());
        assertEquals(payload(), mapper.readTree(persisted.templateJson()));
        assertEquals("consent-" + PHONE, jdbc.queryForObject(
                "SELECT consent_reference FROM messages WHERE id = ?", String.class, persisted.id()));
    }

    @Test
    void forbiddenRecipientRejectsWholeBatchBeforePersistence() throws Exception {
        mvc.perform(enqueueRequest(batch(PHONE, OTHER_PHONE))).andExpect(status().isBadRequest());
        assertNothingEnqueued();
    }

    @Test
    void campaignAndExactBodyAreEnforcedBeforePersistence() throws Exception {
        var wrongCampaign = batch(PHONE).put("campaignId", "outside-pilot");
        var wrongBody = batch(PHONE).put("body", BODY + " ");
        mvc.perform(enqueueRequest(wrongCampaign)).andExpect(status().isBadRequest());
        mvc.perform(enqueueRequest(wrongBody)).andExpect(status().isBadRequest());
        assertNothingEnqueued();
    }

    @Test
    void conflictingIdempotencyKeyRejectsBatchWithoutAddingSecondRecipient() throws Exception {
        ObjectNode original = batch(PHONE);
        mvc.perform(enqueueRequest(original)).andExpect(status().isAccepted());
        ObjectNode conflict = batch(SECOND_PHONE, PHONE);
        conflict.put("expiresAt", original.get("expiresAt").asText());
        ((ObjectNode) conflict.withArray("recipients").get(1)).put("consentReference", "different-consent");
        mvc.perform(enqueueRequest(conflict)).andExpect(status().isBadRequest());
        assertEquals(1L, count("messages"));
        assertEquals(1L, count("message_outbox"));
    }

    @Test
    void apiKeyIsRequiredAndIncorrectKeysCannotEnqueue() throws Exception {
        byte[] json = mapper.writeValueAsBytes(batch(PHONE));
        mvc.perform(post("/v1/rcs/messages").contentType(MediaType.APPLICATION_JSON).content(json))
                .andExpect(status().isUnauthorized());
        mvc.perform(post("/v1/rcs/messages").header("X-API-Key", "incorrect")
                .contentType(MediaType.APPLICATION_JSON).content(json)).andExpect(status().isUnauthorized());
        mvc.perform(get("/v1/rcs/runtime")).andExpect(status().isUnauthorized());
        assertNothingEnqueued();
    }

    @Test
    void validatesConsentExpiryAndRecipientShapeBeforePersistence() throws Exception {
        ObjectNode noConsent = batch(PHONE);
        ((ObjectNode) noConsent.withArray("recipients").get(0)).put("consentReference", " ");
        ObjectNode expired = batch(PHONE).put("expiresAt", Instant.now().minusSeconds(10).toString());
        ObjectNode invalidPhone = batch("5511999999999");
        ObjectNode nullRecipient = batch();
        nullRecipient.withArray("recipients").addNull();
        for (ObjectNode invalid : List.of(noConsent, expired, invalidPhone, nullRecipient, batch())) {
            mvc.perform(enqueueRequest(invalid)).andExpect(status().isBadRequest());
        }
        assertNothingEnqueued();
    }

    @Test
    void runtimeOmitsCredentialsAndMessageBody() throws Exception {
        String response = mvc.perform(get("/v1/rcs/runtime").header("X-API-Key", API_KEY))
                .andExpect(status().isOk())
                .andExpect(jsonPath("$.pilotEnabled").value(true))
                .andExpect(jsonPath("$.pilotAllowedRecipientsCount").value(2))
                .andExpect(jsonPath("$.pilotMaxRequests").value(3))
                .andExpect(jsonPath("$.pilotUsedRequests").value(0))
                .andExpect(jsonPath("$.smsFallbackEnabled").value(false))
                .andReturn().getResponse().getContentAsString();
        assertFalse(response.contains(AUTH_TOKEN));
        assertFalse(response.contains(API_KEY));
        assertFalse(response.contains(PHONE));
        assertFalse(response.contains(BODY));
    }

    @Test
    void signedRawFormAuthenticatesWithoutApiKeyAndEarlyCallbackSurvivesAcceptance() throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        form.put("UnrecognizedExtraField", "Olá + & callback");
        mvc.perform(signedCallback(claim.id(), form)
                        .header("Host", "untrusted.example.test")
                        .header("X-Forwarded-Host", "untrusted.example.test")
                        .header("X-Forwarded-Proto", "http"))
                .andExpect(status().isOk()).andExpect(jsonPath("$.status").value("ok"));
        assertEquals("DELIVERED", current(claim).status());
        assertEquals(SID, current(claim).providerId());
        store.accept(claim, SID);
        assertEquals("DELIVERED", current(claim).status());
        assertEquals(1L, count("rcs_callback_receipts"));
        assertEquals(1L, count("message_webhook_events"));
    }

    @Test
    void duplicateCallbackRetainsFirstReceiptTimeAndOneEvent() throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        mvc.perform(signedCallback(claim.id(), form)).andExpect(status().isOk());
        Instant receipt = jdbc.queryForObject("SELECT received_at FROM rcs_callback_receipts",
                (rs, row) -> rs.getTimestamp(1).toInstant());
        mvc.perform(signedCallback(claim.id(), form)).andExpect(status().isOk());
        assertEquals(1L, count("rcs_callback_receipts"));
        assertEquals(1L, count("message_webhook_events"));
        assertEquals(receipt, jdbc.queryForObject("SELECT received_at FROM rcs_callback_receipts",
                (rs, row) -> rs.getTimestamp(1).toInstant()));
        assertEquals("DELIVERED", current(claim).status());
    }

    @Test
    void deliveredAndReadEvidenceNeverRegressOnOutOfOrderEvents() throws Exception {
        StoredMessage claim = claim(payload());
        store.accept(claim, SID);
        mvc.perform(signedCallback(claim.id(), callbackForm("delivered"))).andExpect(status().isOk());
        mvc.perform(signedCallback(claim.id(), callbackForm("sent"))).andExpect(status().isOk());
        assertEquals("DELIVERED", current(claim).status());
        Map<String, String> read = callbackForm("delivered");
        read.put("EventType", "READ");
        mvc.perform(signedCallback(claim.id(), read)).andExpect(status().isOk());
        assertEquals("READ", current(claim).status());
        Map<String, String> failed = callbackForm("undelivered");
        failed.put("ErrorCode", "63003");
        mvc.perform(signedCallback(claim.id(), failed)).andExpect(status().isOk());
        mvc.perform(signedCallback(claim.id(), callbackForm("sent"))).andExpect(status().isOk());
        assertEquals("READ", current(claim).status());
        assertEquals(4L, count("message_webhook_events"));
    }

    @Test
    void explicitDeliveryFailureDoesNotCreateAnotherSend() throws Exception {
        StoredMessage claim = claim(payload());
        store.accept(claim, SID);
        var failed = callbackForm("failed");
        failed.put("ErrorCode", "63003");
        mvc.perform(signedCallback(claim.id(), failed)).andExpect(status().isOk());
        assertEquals("FAILED", current(claim).status());
        assertEquals("TWILIO_63003", jdbc.queryForObject(
                "SELECT last_error_code FROM messages WHERE id = ?", String.class, claim.id()));
        assertEquals(1L, count("message_outbox"));
        assertTrue(store.claimMessage(claim.id(), Duration.ofMinutes(1)).isEmpty());
    }

    @Test
    void missingBadTamperedAndWrongUrlSignaturesAreRejected() throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        mvc.perform(rawCallback(claim.id(), encode(form))).andExpect(status().isUnauthorized());
        mvc.perform(rawCallback(claim.id(), encode(form)).header("X-Twilio-Signature", "invalid"))
                .andExpect(status().isUnauthorized());
        String signed = signature(CALLBACK + "?messageId=" + claim.id(), form);
        form.put("MessageStatus", "read");
        mvc.perform(rawCallback(claim.id(), encode(form)).header("X-Twilio-Signature", signed))
                .andExpect(status().isUnauthorized());
        mvc.perform(rawCallback(claim.id(), encode(form)).header("X-Twilio-Signature",
                        signature("http://localhost" + CALLBACK_PATH + "?messageId=" + claim.id(), form)))
                .andExpect(status().isUnauthorized());
        assertCallbacksUnchanged(claim);
    }

    @ParameterizedTest
    @CsvSource({"AccountSid,AC99999999999999999999999999999999", "From,rcs:other-brand",
            "To,rcs:+12025550999", "ChannelPrefix,whatsapp"})
    void correctlySignedButMismatchedCorrelationIsRejected(String field, String value) throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        form.put(field, value);
        mvc.perform(signedCallback(claim.id(), form)).andExpect(status().isForbidden());
        assertCallbacksUnchanged(claim);
    }

    @Test
    void callbackCannotReplaceAnAlreadyCorrelatedProviderId() throws Exception {
        StoredMessage claim = claim(payload());
        store.accept(claim, OTHER_SID);
        mvc.perform(signedCallback(claim.id(), callbackForm("delivered"))).andExpect(status().isForbidden());
        assertEquals("ACCEPTED", current(claim).status());
        assertEquals(OTHER_SID, current(claim).providerId());
        assertEquals(0L, count("message_webhook_events"));
        assertEquals(0L, count("rcs_callback_receipts"));
    }

    @Test
    void callbackCannotMutateMetaBacklogOrAnUnsubmittedRcsMessage() throws Exception {
        StoredMessage meta = claim(mapper.createObjectNode().put("name", "meta_template"));
        mvc.perform(signedCallback(meta.id(), callbackForm("delivered"))).andExpect(status().isForbidden());
        assertCallbacksUnchanged(meta);
        UUID pending = store.enqueue(List.of(new NewMessage(CAMPAIGN, SECOND_PHONE, payload().toString(),
                "consent-second", Instant.now().plusSeconds(3600)))).getFirst();
        var form = callbackForm("delivered");
        form.put("To", "rcs:" + SECOND_PHONE);
        mvc.perform(signedCallback(pending, form)).andExpect(status().isForbidden());
        assertEquals("PENDING", store.get(pending).orElseThrow().status());
        assertEquals(0L, count("message_webhook_events"));
    }

    @ParameterizedTest
    @ValueSource(strings = {"accepted", "queued", "sending", "scheduled", "future-unknown-status"})
    void nonDeliveryAndUnknownStatusesAreIgnored(String providerStatus) throws Exception {
        StoredMessage claim = claim(payload());
        mvc.perform(signedCallback(claim.id(), callbackForm(providerStatus)))
                .andExpect(status().isOk()).andExpect(jsonPath("$.status").value("ignored"));
        assertCallbacksUnchanged(claim);
    }

    @ParameterizedTest
    @ValueSource(strings = {"&MessageStatus=read", "&Message%53tatus=read", "&Broken=%ZZ", "&Broken=%C3%28", "&noEquals", "&"})
    void malformedAndDuplicateDecodedFormNamesAreRejected(String suffix) throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        mvc.perform(rawCallback(claim.id(), encode(form) + suffix)
                        .header("X-Twilio-Signature", signature(CALLBACK + "?messageId=" + claim.id(), form)))
                .andExpect(status().isBadRequest());
        assertCallbacksUnchanged(claim);
    }

    @Test
    void malformedProviderIdAndCallbackQueryAreRejected() throws Exception {
        StoredMessage claim = claim(payload());
        Map<String, String> form = callbackForm("delivered");
        form.put("MessageSid", "not-a-message-sid");
        mvc.perform(signedCallback(claim.id(), form)).andExpect(status().isBadRequest());
        for (String query : List.of("", "?messageId=bad", "?messageId=" + claim.id() + "&messageId=" + claim.id())) {
            mvc.perform(post(CALLBACK_PATH + query).contentType(MediaType.APPLICATION_FORM_URLENCODED)
                            .content(encode(form).getBytes(StandardCharsets.UTF_8)))
                    .andExpect(status().isBadRequest());
        }
        assertCallbacksUnchanged(claim);
    }

    private ObjectNode batch(String... phones) {
        ObjectNode batch = mapper.createObjectNode().put("campaignId", CAMPAIGN).put("body", BODY)
                .put("expiresAt", Instant.now().plusSeconds(3600).truncatedTo(ChronoUnit.MILLIS).toString());
        var recipients = batch.putArray("recipients");
        for (String phone : phones) recipients.addObject().put("phone", phone).put("consentReference", "consent-" + phone);
        return batch;
    }

    private MockHttpServletRequestBuilder enqueueRequest(ObjectNode batch) throws Exception {
        return post("/v1/rcs/messages").header("X-API-Key", API_KEY).contentType(MediaType.APPLICATION_JSON)
                .content(mapper.writeValueAsBytes(batch));
    }

    private ObjectNode payload() {
        return mapper.createObjectNode().put("channel", "rcs").put("body", BODY);
    }

    private StoredMessage claim(ObjectNode payload) {
        UUID id = store.enqueue(List.of(new NewMessage(CAMPAIGN, PHONE, payload.toString(), "test-consent",
                Instant.now().plusSeconds(3600)))).getFirst();
        return store.claimMessage(id, Duration.ofMinutes(1)).orElseThrow();
    }

    private StoredMessage current(StoredMessage message) {
        return store.get(message.id()).orElseThrow();
    }

    private Map<String, String> callbackForm(String providerStatus) {
        var form = new LinkedHashMap<String, String>();
        form.put("To", "rcs:" + PHONE);
        form.put("MessageStatus", providerStatus);
        form.put("MessageSid", SID);
        form.put("From", SENDER);
        form.put("AccountSid", ACCOUNT);
        form.put("ChannelPrefix", "rcs");
        return form;
    }

    private MockHttpServletRequestBuilder signedCallback(UUID id, Map<String, String> form) throws Exception {
        return rawCallback(id, encode(form)).header("X-Twilio-Signature", signature(CALLBACK + "?messageId=" + id, form));
    }

    private MockHttpServletRequestBuilder rawCallback(UUID id, String rawForm) {
        // Deliberately use raw bytes, not MockMvc .param(): ApiAuthentication consumes and wraps the input stream.
        return post(CALLBACK_PATH + "?messageId=" + id).contentType(MediaType.APPLICATION_FORM_URLENCODED)
                .content(rawForm.getBytes(StandardCharsets.UTF_8));
    }

    private static String encode(Map<String, String> form) {
        return form.entrySet().stream().map(entry -> URLEncoder.encode(entry.getKey(), StandardCharsets.UTF_8)
                + "=" + URLEncoder.encode(entry.getValue(), StandardCharsets.UTF_8)).collect(Collectors.joining("&"));
    }

    private static String signature(String exactUrl, Map<String, String> form) throws Exception {
        StringBuilder canonical = new StringBuilder(exactUrl);
        new TreeMap<>(form).forEach((key, value) -> canonical.append(key).append(value));
        Mac hmac = Mac.getInstance("HmacSHA1");
        hmac.init(new SecretKeySpec(AUTH_TOKEN.getBytes(StandardCharsets.UTF_8), "HmacSHA1"));
        return Base64.getEncoder().encodeToString(hmac.doFinal(canonical.toString().getBytes(StandardCharsets.UTF_8)));
    }

    private long count(String table) {
        return jdbc.queryForObject("SELECT count(*) FROM " + table, Long.class);
    }

    private void assertNothingEnqueued() {
        assertEquals(0L, count("messages"));
        assertEquals(0L, count("message_outbox"));
        assertEquals(0, pilot.usedRequests());
    }

    private void assertCallbacksUnchanged(StoredMessage claim) {
        assertEquals("SUBMITTING", current(claim).status());
        assertNull(current(claim).providerId());
        assertEquals(0L, count("message_webhook_events"));
        assertEquals(0L, count("rcs_callback_receipts"));
    }
}
