package com.example.messaging.rcs;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

/** Configuration and validation only: no initialize call, database access or HTTP. */
class RcsPilotPolicyTest {
    private static final String PREFIX = "messaging.rcs.pilot.";
    private static final String CAMPAIGN = "rcs-pilot-policy";
    private static final String RECIPIENT = "+12025550100";
    private static final String BODY = "Mensagem de teste autorizada.";
    private static final ObjectMapper MAPPER = new ObjectMapper();

    @ParameterizedTest
    @ValueSource(strings = {"mock", "meta"})
    void otherModesIgnoreEvenMalformedRcsPilotSettings(String mode) {
        var environment = new MockEnvironment().withProperty("messaging.mode", mode)
                .withProperty(PREFIX + "enabled", "not-a-boolean")
                .withProperty(PREFIX + "max-requests", "not-a-number")
                .withProperty(PREFIX + "recipients", "not-a-recipient");

        RcsPilot policy = policy(environment);

        assertFalse(policy.active());
        assertFalse(policy.enabled());
        assertNull(policy.campaignId());
        assertEquals(0, policy.maxRequests());
        assertEquals(0, policy.allowedRecipientsCount());
        assertEquals(0, policy.usedRequests());
        assertEquals("RCS_MODE_REQUIRED", policy.rejectionCode(CAMPAIGN, RECIPIENT, payload(BODY)));
        assertEquals(RcsPilot.Reservation.CONFIG_MISMATCH, policy.reserve());
    }

    @Test
    void missingModeDoesNotActivateRcs() {
        RcsPilot policy = policy(new MockEnvironment());

        assertFalse(policy.active());
        assertFalse(policy.enabled());
        assertEquals("RCS_MODE_REQUIRED", policy.rejectionCode(null, null, null));
    }

    @Test
    void rcsEnablesThePilotByDefaultAndUsesTenRequests() {
        RcsPilot policy = policy(validEnvironment());

        assertTrue(policy.active());
        assertTrue(policy.enabled());
        assertEquals(CAMPAIGN, policy.campaignId());
        assertEquals(1, policy.allowedRecipientsCount());
        assertEquals(10, policy.maxRequests());
        assertNull(policy.rejectionCode(CAMPAIGN, RECIPIENT, payload(BODY)));
    }

    @Test
    void unconfiguredRcsFailsBeforeAnySendCanBeAuthorized() {
        assertThrows(IllegalArgumentException.class,
                () -> policy(new MockEnvironment().withProperty("messaging.mode", "twilio-rcs")));
    }

    @ParameterizedTest
    @ValueSource(strings = {"campaign-id", "recipients", "body"})
    void enabledPilotRejectsBlankRequiredValues(String setting) {
        var error = assertThrows(IllegalArgumentException.class,
                () -> policy(validEnvironment().withProperty(PREFIX + setting, " \t ")));

        assertTrue(error.getMessage().contains(PREFIX + setting));
        assertFalse(error.getMessage().contains(RECIPIENT));
        assertFalse(error.getMessage().contains(BODY));
    }

    @Test
    void explicitlyDisablingPilotKeepsRcsPayloadAndRecipientValidation() {
        var environment = new MockEnvironment().withProperty("messaging.mode", "twilio-rcs")
                .withProperty(PREFIX + "enabled", "false")
                .withProperty(PREFIX + "max-requests", "not-a-number")
                .withProperty(PREFIX + "recipients", "not-a-recipient");
        RcsPilot policy = policy(environment);

        assertTrue(policy.active());
        assertFalse(policy.enabled());
        assertEquals(0, policy.usedRequests());
        assertEquals(RcsPilot.Reservation.RESERVED, policy.reserve());
        assertNull(policy.rejectionCode("any-valid-campaign", "+12025550101", payload("Another valid body")));
        assertEquals("RCS_INVALID_RECIPIENT", policy.rejectionCode(CAMPAIGN, "12025550100", payload(BODY)));
        assertEquals("RCS_INVALID_PAYLOAD", policy.rejectionCode(CAMPAIGN, RECIPIENT,
                MAPPER.createObjectNode().put("name", "a_whatsapp_template")));
        assertEquals("RCS_INVALID_CAMPAIGN", policy.rejectionCode(" ", RECIPIENT, payload(BODY)));
    }

    @Test
    void enabledPilotRequiresExactCampaignRecipientAndBody() {
        RcsPilot policy = policy(validEnvironment());

        assertEquals("RCS_PILOT_CAMPAIGN_NOT_ALLOWED",
                policy.rejectionCode(CAMPAIGN + " ", RECIPIENT, payload(BODY)));
        assertEquals("RCS_PILOT_RECIPIENT_NOT_ALLOWED",
                policy.rejectionCode(CAMPAIGN, "+12025550101", payload(BODY)));
        assertEquals("RCS_PILOT_BODY_NOT_ALLOWED",
                policy.rejectionCode(CAMPAIGN, RECIPIENT, payload(BODY + " ")));
        assertEquals("RCS_PILOT_BODY_NOT_ALLOWED",
                policy.rejectionCode(CAMPAIGN, RECIPIENT, payload(BODY.toUpperCase())));
        assertEquals("RCS_INVALID_RECIPIENT",
                policy.rejectionCode(CAMPAIGN, " " + RECIPIENT, payload(BODY)));
    }

    @Test
    void acceptsFiveUniqueCsvRecipientsAndTrimsOnlyTheirSurroundingWhitespace() {
        RcsPilot policy = policy(validEnvironment().withProperty(PREFIX + "recipients",
                " +12025550100, +12025550101,+12025550102,+12025550103,+12025550104 "));

        assertEquals(5, policy.allowedRecipientsCount());
        assertNull(policy.rejectionCode(CAMPAIGN, "+12025550104", payload(BODY)));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "12025550100", "+01234567", "+123456", "+1234567890123456",
            "+12025550100,", ",+12025550100", "+12025550100, ,+12025550101",
            "+12025550100,+12025550100", "+12025550100, +12025550100 ",
            "+12025550100,+12025550101,+12025550102,+12025550103,+12025550104,+12025550105"})
    void rejectsInvalidAllowlistWithoutIncludingPhoneNumbersInTheError(String value) {
        var error = assertThrows(IllegalArgumentException.class,
                () -> policy(validEnvironment().withProperty(PREFIX + "recipients", value)));

        assertTrue(error.getMessage().contains(PREFIX + "recipients"));
        assertFalse(error.getMessage().contains(RECIPIENT));
        assertNull(error.getCause());
    }

    @ParameterizedTest
    @ValueSource(strings = {"0", "-1", "101", "not-a-number", "2147483648", "999999999999999999999999"})
    void invalidRequestLimitsFailWithSanitizedConfigurationErrors(String value) {
        var error = assertThrows(IllegalArgumentException.class,
                () -> policy(validEnvironment().withProperty(PREFIX + "max-requests", value)));

        assertTrue(error.getMessage().startsWith(PREFIX + "max-requests "));
        assertNull(error.getCause());
        if (value.length() > 3) assertFalse(error.getMessage().contains(value));
    }

    @ParameterizedTest
    @ValueSource(ints = {1, 100})
    void requestLimitBoundariesAreAllowed(int limit) {
        RcsPilot policy = policy(validEnvironment().withProperty(PREFIX + "max-requests", " " + limit + " "));

        assertEquals(limit, policy.maxRequests());
    }

    @Test
    void bodyAndCampaignLengthBoundariesAreEnforced() {
        String maximumBody = "x".repeat(1600);
        RcsPilot policy = policy(validEnvironment()
                .withProperty(PREFIX + "body", maximumBody)
                .withProperty(PREFIX + "campaign-id", "c".repeat(120)));

        assertNull(policy.rejectionCode("c".repeat(120), RECIPIENT, payload(maximumBody)));
        assertThrows(IllegalArgumentException.class,
                () -> policy(validEnvironment().withProperty(PREFIX + "body", "x".repeat(1601))));
        assertThrows(IllegalArgumentException.class,
                () -> policy(validEnvironment().withProperty(PREFIX + "campaign-id", "c".repeat(121))));
    }

    @ParameterizedTest
    @ValueSource(strings = {"null", "[]", "{}", "{\"channel\":\"rcs\"}",
            "{\"channel\":\"whatsapp\",\"body\":\"hello\"}",
            "{\"channel\":\"RCS\",\"body\":\"hello\"}",
            "{\"channel\":\"rcs\",\"body\":42}",
            "{\"channel\":\"rcs\",\"body\":\"   \"}",
            "{\"channel\":\"rcs\",\"body\":\"hello\",\"fallback\":\"sms\"}"})
    void rejectsOtherChannelsMalformedPayloadsAndAdditionalFields(String json) throws Exception {
        RcsPilot policy = policy(validEnvironment());

        assertEquals("RCS_INVALID_PAYLOAD", policy.rejectionCode(CAMPAIGN, RECIPIENT, MAPPER.readTree(json)));
    }

    @Test
    void nullAndOverlongPayloadBodiesFailOutsidePilotToo() {
        RcsPilot policy = policy(new MockEnvironment().withProperty("messaging.mode", "twilio-rcs")
                .withProperty(PREFIX + "enabled", "false"));

        assertEquals("RCS_INVALID_PAYLOAD", policy.rejectionCode(CAMPAIGN, RECIPIENT, null));
        assertEquals("RCS_INVALID_PAYLOAD", policy.rejectionCode(CAMPAIGN, RECIPIENT, payload("x".repeat(1601))));
        assertEquals("RCS_INVALID_CAMPAIGN", policy.rejectionCode(null, RECIPIENT, payload(BODY)));
        assertEquals("RCS_INVALID_RECIPIENT", policy.rejectionCode(CAMPAIGN, null, payload(BODY)));
    }

    private static RcsPilot policy(MockEnvironment environment) {
        // This DataSource only satisfies transaction-manager wiring; tests never connect to it.
        var dataSource = new DriverManagerDataSource("jdbc:postgresql://127.0.0.1:1/not-used", "not-used", "not-used");
        return new RcsPilot(new JdbcTemplate(dataSource), environment, MAPPER);
    }

    private static MockEnvironment validEnvironment() {
        return new MockEnvironment().withProperty("messaging.mode", "twilio-rcs")
                .withProperty(PREFIX + "campaign-id", CAMPAIGN)
                .withProperty(PREFIX + "recipients", RECIPIENT)
                .withProperty(PREFIX + "body", BODY);
    }

    private static JsonNode payload(String body) {
        return MAPPER.createObjectNode().put("channel", "rcs").put("body", body);
    }
}
