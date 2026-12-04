package com.example.messaging.pilot;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

class PilotPolicyTest {
    private static final String PREFIX = "messaging.meta.pilot.";
    private static final String RECIPIENT = "+19995550001";
    private static final ObjectMapper MAPPER = new ObjectMapper();

    @Test
    void mockIgnoresEvenMalformedPilotSettings() {
        MockEnvironment environment = new MockEnvironment().withProperty("messaging.mode", "mock")
                .withProperty(PREFIX + "enabled", "not-a-boolean")
                .withProperty(PREFIX + "recipients", "invalid")
                .withProperty(PREFIX + "max-requests", "not-an-integer");

        assertDisabled(PilotPolicy.from(environment));
    }

    @Test
    void absentModeDoesNotEnableTheLivePilot() {
        assertDisabled(PilotPolicy.from(new MockEnvironment()));
    }

    @Test
    void metaEnablesPilotByDefaultAndUsesDefaultRequestLimit() {
        PilotPolicy policy = PilotPolicy.from(validEnvironment());

        assertTrue(policy.enabled());
        assertEquals("pilot-campaign", policy.campaignId());
        assertEquals(10, policy.maxRequests());
        assertEquals(1, policy.allowedRecipientsCount());
        assertNull(policy.rejectionCode("pilot-campaign", RECIPIENT, template()));
    }

    @Test
    void explicitMetaDisableIgnoresInvalidPilotConfiguration() {
        MockEnvironment environment = new MockEnvironment().withProperty("messaging.mode", "meta")
                .withProperty(PREFIX + "enabled", "false")
                .withProperty(PREFIX + "max-requests", "not-an-integer");

        assertDisabled(PilotPolicy.from(environment));
    }

    @Test
    void unconfiguredMetaFailsBeforeAnyPilotCanRun() {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(new MockEnvironment().withProperty("messaging.mode", "meta")));
    }

    @Test
    void acceptsFiveUniqueRecipientsAndTrimsCsvWhitespace() {
        PilotPolicy policy = PilotPolicy.from(validEnvironment().withProperty(PREFIX + "recipients",
                " +19995550001, +19995550002,+19995550003,+19995550004,+19995550005 "));

        assertEquals(5, policy.allowedRecipientsCount());
        assertNull(policy.rejectionCode("pilot-campaign", "+19995550005", template()));
    }

    @ParameterizedTest
    @ValueSource(strings = {"campaign-id", "recipients", "template-name", "template-language"})
    void rejectsBlankRequiredSettings(String property) {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + property, "  ")));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "19995550001", "+01234567", "+123456", "+1234567890123456",
            "+19995550001,", ",+19995550001", "+19995550001, ,+19995550002",
            "+19995550001,+19995550001", "+19995550001, +19995550001 ",
            "+19995550001,+19995550002,+19995550003,+19995550004,+19995550005,+19995550006"})
    void rejectsInvalidRecipientListsWithoutDisclosingTheirValues(String configured) {
        IllegalArgumentException error = assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "recipients", configured)));

        assertFalse(error.getMessage().contains("+19995550001"));
        assertTrue(error.getMessage().contains(PREFIX + "recipients"));
    }

    @Test
    void rejectsOverlongCampaignId() {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "campaign-id", "a".repeat(121))));
    }

    @ParameterizedTest
    @ValueSource(strings = {"Uppercase", "name-with-hyphen", "name with spaces"})
    void rejectsInvalidTemplateNames(String configured) {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "template-name", configured)));
    }

    @Test
    void rejectsOverlongTemplateName() {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "template-name", "a".repeat(513))));
    }

    @ParameterizedTest
    @ValueSource(strings = {"e", "en-US", "en1", "abcdefghijklmnopq"})
    void rejectsInvalidTemplateLanguages(String configured) {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "template-language", configured)));
    }

    @ParameterizedTest
    @ValueSource(strings = {"0", "-1", "101", "not-an-integer"})
    void rejectsInvalidRequestLimits(String configured) {
        assertThrows(IllegalArgumentException.class,
                () -> PilotPolicy.from(validEnvironment().withProperty(PREFIX + "max-requests", configured)));
    }

    @ParameterizedTest
    @ValueSource(ints = {1, 100})
    void acceptsRequestLimitBoundaries(int configured) {
        assertEquals(configured, PilotPolicy.from(validEnvironment()
                .withProperty(PREFIX + "max-requests", Integer.toString(configured))).maxRequests());
    }

    @Test
    void rejectionCodesHaveDeterministicPrecedenceAndRequireExactMatches() {
        PilotPolicy policy = PilotPolicy.from(validEnvironment());

        assertEquals("PILOT_CAMPAIGN_NOT_ALLOWED", policy.rejectionCode(null, null, null));
        assertEquals("PILOT_CAMPAIGN_NOT_ALLOWED", policy.rejectionCode(" pilot-campaign ", RECIPIENT, template()));
        assertEquals("PILOT_RECIPIENT_NOT_ALLOWED", policy.rejectionCode("pilot-campaign", null, null));
        assertEquals("PILOT_RECIPIENT_NOT_ALLOWED", policy.rejectionCode("pilot-campaign", "+19995550002", template()));
        assertEquals("PILOT_RECIPIENT_NOT_ALLOWED", policy.rejectionCode("pilot-campaign", " " + RECIPIENT, template()));
        assertEquals("PILOT_TEMPLATE_NOT_ALLOWED", policy.rejectionCode("pilot-campaign", RECIPIENT, null));
    }

    @ParameterizedTest
    @ValueSource(strings = {"null", "[]", "{}", "{\"name\":\"other_template\",\"language\":{\"code\":\"en_US\"}}",
            "{\"name\":\"pilot_template\",\"language\":{\"code\":\"pt_BR\"}}",
            "{\"name\":\"pilot_template\",\"language\":\"en_US\"}"})
    void rejectsOtherOrMalformedTemplates(String json) throws Exception {
        PilotPolicy policy = PilotPolicy.from(validEnvironment());

        assertEquals("PILOT_TEMPLATE_NOT_ALLOWED",
                policy.rejectionCode("pilot-campaign", RECIPIENT, MAPPER.readTree(json)));
    }

    @Test
    void exceptionExposesOnlyTheMachineReadableCodeAndGenericMessage() {
        PilotRejectedException error = new PilotRejectedException("PILOT_RECIPIENT_NOT_ALLOWED");

        assertInstanceOf(IllegalArgumentException.class, error);
        assertEquals("PILOT_RECIPIENT_NOT_ALLOWED", error.code());
        assertEquals("Pilot request rejected", error.getMessage());
    }

    private static MockEnvironment validEnvironment() {
        return new MockEnvironment().withProperty("messaging.mode", "meta")
                .withProperty(PREFIX + "campaign-id", "pilot-campaign")
                .withProperty(PREFIX + "recipients", RECIPIENT)
                .withProperty(PREFIX + "template-name", "pilot_template")
                .withProperty(PREFIX + "template-language", "en_US");
    }

    private static JsonNode template() {
        var template = MAPPER.createObjectNode().put("name", "pilot_template");
        template.putObject("language").put("code", "en_US");
        return template;
    }

    private static void assertDisabled(PilotPolicy policy) {
        assertFalse(policy.enabled());
        assertNull(policy.campaignId());
        assertEquals(0, policy.maxRequests());
        assertEquals(0, policy.allowedRecipientsCount());
        assertNull(policy.rejectionCode(null, null, null));
    }
}
