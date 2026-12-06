package com.example.messaging.gateway;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import java.io.IOException;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Objects;

/**
 * Read-only: lists the message templates of a WhatsApp Business Account with the token of
 * the BM that owns it, so the Eva never needs the BM tokens. Never sends messages.
 */
public final class MetaTemplateClient {
    private static final int MAX_PAGES = 20;
    private final ObjectMapper mapper;
    private final URI graphBase;
    private final String apiVersion;
    private final Duration timeout;
    private final HttpClient client;

    public MetaTemplateClient(ObjectMapper mapper, URI graphBase, String apiVersion, Duration timeout) {
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        this.graphBase = Objects.requireNonNull(graphBase, "graphBase");
        if (apiVersion == null || !apiVersion.matches("v[0-9]+\\.[0-9]+")) {
            throw new IllegalArgumentException("An explicit Meta API version such as vN.N is required");
        }
        this.apiVersion = apiVersion;
        this.timeout = Objects.requireNonNull(timeout, "timeout");
        this.client = HttpClient.newBuilder().connectTimeout(timeout)
                .followRedirects(HttpClient.Redirect.NEVER).build();
    }

    public ArrayNode list(String wabaId, String accessToken) throws IOException, InterruptedException {
        if (wabaId == null || !wabaId.matches("[0-9]{5,32}")) throw new IllegalArgumentException("Invalid wabaId");
        ArrayNode all = mapper.createArrayNode();
        String after = null;
        for (int page = 0; page < MAX_PAGES; page++) {
            String query = "fields=id,name,language,status,category,components,rejected_reason&limit=100"
                    + (after == null ? "" : "&after=" + URLEncoder.encode(after, StandardCharsets.UTF_8));
            URI uri = graphBase.resolve("/" + apiVersion + "/" + wabaId + "/message_templates?" + query);
            HttpRequest request = HttpRequest.newBuilder(uri).timeout(timeout)
                    .header("Authorization", "Bearer " + accessToken)
                    .header("Accept", "application/json").GET().build();
            HttpResponse<byte[]> response = client.send(request, HttpResponse.BodyHandlers.ofByteArray());
            if (response.statusCode() < 200 || response.statusCode() >= 300) {
                throw new IOException("Meta template listing failed with HTTP " + response.statusCode());
            }
            JsonNode body = mapper.readTree(response.body());
            for (JsonNode row : body.path("data")) all.add(row);
            JsonNode paging = body.path("paging");
            after = paging.path("next").isTextual() && paging.path("cursors").path("after").isTextual()
                    ? paging.path("cursors").path("after").asText() : null;
            if (after == null) break;
        }
        return all;
    }
}
