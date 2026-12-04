package com.example.messaging;

import jakarta.servlet.ServletInputStream;
import jakarta.servlet.http.HttpServletRequest;
import org.junit.jupiter.api.Test;
import org.springframework.mock.env.MockEnvironment;
import org.springframework.mock.web.MockHttpServletRequest;
import org.springframework.mock.web.MockHttpServletResponse;

import java.util.concurrent.atomic.AtomicBoolean;

import static org.junit.jupiter.api.Assertions.*;

class ApiAuthenticationTest {
    private static final int MAX_BODY_BYTES = 1_048_576;
    private static final String API_KEY = "test-api-key-that-is-not-a-production-secret";
    private final ApiAuthentication filter = new ApiAuthentication(
            new MockEnvironment().withProperty("messaging.api-key", API_KEY));

    @Test
    void rejectsMissingApiKeyWithoutInvokingTheApplication() throws Exception {
        var request = new MockHttpServletRequest("POST", "/v1/messages");
        request.setContent("{}".getBytes(java.nio.charset.StandardCharsets.UTF_8));
        var response = new MockHttpServletResponse();
        var invoked = new AtomicBoolean();

        filter.doFilter(request, response, (req, res) -> invoked.set(true));

        assertEquals(401, response.getStatus());
        assertFalse(invoked.get());
    }

    @Test
    void rejectsDeclaredOversizeBeforeReadingTheBody() throws Exception {
        var request = new MockHttpServletRequest("POST", "/webhooks/whatsapp") {
            @Override public long getContentLengthLong() { return MAX_BODY_BYTES + 1L; }
            @Override public int getContentLength() { return MAX_BODY_BYTES + 1; }
            @Override public ServletInputStream getInputStream() {
                throw new AssertionError("An oversized declared body must not be read");
            }
        };
        var response = new MockHttpServletResponse();
        var invoked = new AtomicBoolean();

        filter.doFilter(request, response, (req, res) -> invoked.set(true));

        assertEquals(413, response.getStatus());
        assertFalse(invoked.get());
    }

    @Test
    void rejectsOversizeChunkedBodyWithUnknownContentLength() throws Exception {
        var request = unknownLengthWebhook();
        request.addHeader("Transfer-Encoding", "chunked");
        request.setContent(new byte[MAX_BODY_BYTES + 1]);
        var response = new MockHttpServletResponse();
        var invoked = new AtomicBoolean();

        assertEquals(-1, request.getContentLengthLong());
        filter.doFilter(request, response, (req, res) -> invoked.set(true));

        assertEquals(413, response.getStatus());
        assertFalse(invoked.get());
    }

    @Test
    void preservesExactWebhookBytesAtTheLimitForSignatureVerification() throws Exception {
        byte[] body = new byte[MAX_BODY_BYTES];
        for (int i = 0; i < body.length; i++) body[i] = (byte) (i * 31);
        var request = unknownLengthWebhook();
        request.setContent(body);
        var response = new MockHttpServletResponse();
        var invoked = new AtomicBoolean();

        filter.doFilter(request, response, (req, res) -> {
            invoked.set(true);
            var forwarded = (HttpServletRequest) req;
            assertEquals(body.length, forwarded.getContentLengthLong());
            assertArrayEquals(body, forwarded.getInputStream().readAllBytes());
        });

        assertEquals(200, response.getStatus());
        assertTrue(invoked.get());
    }

    private static MockHttpServletRequest unknownLengthWebhook() {
        return new MockHttpServletRequest("POST", "/webhooks/whatsapp") {
            @Override public long getContentLengthLong() { return -1; }
            @Override public int getContentLength() { return -1; }
        };
    }
}
