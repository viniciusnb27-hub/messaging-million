package com.example.messaging.gateway;

import static org.junit.jupiter.api.Assertions.*;

import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.ValueSource;

class TwilioRcsWebhookSupportTest {
    // Official independent vector: https://www.twilio.com/docs/usage/security
    private static final String VECTOR_URL = "https://example.com/myapp.php?foo=1&bar=2";
    private static final String VECTOR_SIGNATURE = "L/OH5YylLD5NRKLltdqwSvS0BnU=";
    private static final String VECTOR_TOKEN = "12345";
    private static final Map<String, String> VECTOR_FORM = Map.of(
            "Digits", "1234", "To", "+18005551212", "From", "+14158675310",
            "Caller", "+14158675310", "CallSid", "CA1234567890ABCDE");

    @Test
    void verifiesOfficialTwilioVectorIncludingOriginalQueryAndCaseSensitiveOrder() {
        assertTrue(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, VECTOR_FORM, VECTOR_SIGNATURE, VECTOR_TOKEN));
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, VECTOR_FORM, VECTOR_SIGNATURE, "wrong-token"));
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL.replace("https:", "http:"),
                VECTOR_FORM, VECTOR_SIGNATURE, VECTOR_TOKEN));
        assertFalse(TwilioRcsWebhookSupport.verifySignature("https://example.com/myapp.php?bar=2&foo=1",
                VECTOR_FORM, VECTOR_SIGNATURE, VECTOR_TOKEN));
    }

    @Test
    void queryParametersMustNotBeAppendedAgainAsPostFields() {
        Map<String, String> wrongForm = new HashMap<>(VECTOR_FORM);
        wrongForm.put("foo", "1");
        wrongForm.put("bar", "2");
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, wrongForm, VECTOR_SIGNATURE, VECTOR_TOKEN));
    }

    @Test
    void authenticatesEveryParameterIncludingUnknownFieldsAndWhitespace() {
        Map<String, String> altered = new HashMap<>(VECTOR_FORM);
        altered.put("FutureTwilioField", "value");
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, altered, VECTOR_SIGNATURE, VECTOR_TOKEN));
        altered.remove("FutureTwilioField");
        altered.put("Digits", "1234 ");
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, altered, VECTOR_SIGNATURE, VECTOR_TOKEN));
    }

    @ParameterizedTest
    @ValueSource(strings = {"", "invalid", "L/OH5YylLD5NRKLltdqwSvS0BnU!", "AAAAAAAAAAAAAAAAAAAAAAAAAAA="})
    void rejectsInvalidSignatureWithoutThrowing(String signature) {
        assertFalse(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, VECTOR_FORM, signature, VECTOR_TOKEN));
    }

    @Test
    void decodesUtf8PlusEscapesUnknownFieldsAndPreservesWhitespace() {
        Map<String, String> form = parse("To=rcs%3A%2B5511999999999&Body=+Ol%C3%A1+%2B+%26+%3D+%F0%9F%9A%80+"
                + "&MessageStatus=delivered&FutureField=&Future%4Bey=ok");
        assertEquals("rcs:+5511999999999", form.get("To"));
        assertEquals(" Olá + & = 🚀 ", form.get("Body"));
        assertEquals("", form.get("FutureField"));
        assertEquals("ok", form.get("FutureKey"));
        assertThrows(UnsupportedOperationException.class, () -> form.put("new", "value"));
    }

    @Test
    void parsedFormMatchesTheIndependentSignatureVector() {
        Map<String, String> form = parse("Digits=1234&To=%2B18005551212&From=%2B14158675310"
                + "&Caller=%2B14158675310&CallSid=CA1234567890ABCDE");
        assertTrue(TwilioRcsWebhookSupport.verifySignature(VECTOR_URL, form, VECTOR_SIGNATURE, VECTOR_TOKEN));
    }

    @ParameterizedTest
    @ValueSource(strings = {"A=1&A=2", "A=1&%41=2", "MessageStatus=sent&MessageStatus=delivered",
            "A=%", "A=%2", "A=%GG", "A=%C3%28", "A=%ED%A0%80", "A=%C0%AF", "=value",
            "missingEquals", "&A=1", "A=1&", "A=1&&B=2", "%00Name=value"})
    void rejectsMalformedOrDuplicateFormBeforeStateChange(String body) {
        assertThrows(IllegalArgumentException.class, () -> parse(body));
    }

    @Test
    void rejectsMalformedRawUtf8AndSizeLimits() {
        assertThrows(IllegalArgumentException.class, () -> TwilioRcsWebhookSupport.parseForm(null));
        assertThrows(IllegalArgumentException.class, () -> TwilioRcsWebhookSupport.parseForm(new byte[0]));
        assertThrows(IllegalArgumentException.class, () -> TwilioRcsWebhookSupport.parseForm(
                new byte[]{'A', '=', (byte) 0xC3, (byte) 0x28}));
        assertThrows(IllegalArgumentException.class,
                () -> TwilioRcsWebhookSupport.parseForm(new byte[TwilioRcsWebhookSupport.MAX_FORM_BYTES + 1]));
        assertThrows(IllegalArgumentException.class, () -> parse("a".repeat(257) + "=value"));
        assertThrows(IllegalArgumentException.class, () -> parse("Body=" + "a".repeat(16_385)));
        StringBuilder tooMany = new StringBuilder();
        for (int i = 0; i < 101; i++) {
            if (i > 0) {
                tooMany.append('&');
            }
            tooMany.append('A').append(i).append("=value");
        }
        assertThrows(IllegalArgumentException.class, () -> parse(tooMany.toString()));
    }

    @ParameterizedTest
    @CsvSource({"accepted,ACCEPTED", "queued,ACCEPTED", "sending,ACCEPTED", "scheduled,ACCEPTED",
            "sent,SENT", "delivered,DELIVERED", "read,READ", "failed,FAILED", "undelivered,FAILED",
            "canceled,FAILED"})
    void mapsOnlyKnownProviderStatus(String provider, String internal) {
        assertEquals(internal, TwilioRcsWebhookSupport.canonicalStatus(Map.of("MessageStatus", provider)));
    }

    @Test
    void supportsReadReceiptWithoutOverridingFailureOrInventingUnknownStatus() {
        assertEquals("READ", TwilioRcsWebhookSupport.canonicalStatus(Map.of("MessageStatus", "delivered", "EventType", "READ")));
        assertEquals("FAILED", TwilioRcsWebhookSupport.canonicalStatus(Map.of("MessageStatus", "failed", "EventType", "READ")));
        assertNull(TwilioRcsWebhookSupport.canonicalStatus(Map.of("MessageStatus", "future_status", "EventType", "READ")));
        assertNull(TwilioRcsWebhookSupport.canonicalStatus(Map.of("EventType", "READ")));
        assertNull(TwilioRcsWebhookSupport.canonicalStatus(Map.of()));
    }

    @Test
    void validatesMessageSidWithoutAcceptingOtherChannelsIdentifiers() {
        assertTrue(TwilioRcsWebhookSupport.isMessageSid("SM" + "a".repeat(32)));
        assertTrue(TwilioRcsWebhookSupport.isMessageSid("MM" + "1".repeat(32)));
        assertFalse(TwilioRcsWebhookSupport.isMessageSid(null));
        assertFalse(TwilioRcsWebhookSupport.isMessageSid("SMshort"));
        assertFalse(TwilioRcsWebhookSupport.isMessageSid("AC" + "a".repeat(32)));
        assertFalse(TwilioRcsWebhookSupport.isMessageSid("SM" + "z".repeat(32)));
    }

    private Map<String, String> parse(String value) {
        return TwilioRcsWebhookSupport.parseForm(value.getBytes(StandardCharsets.UTF_8));
    }
}
