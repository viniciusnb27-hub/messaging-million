package com.example.messaging.queue;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import software.amazon.awssdk.services.sqs.SqsClient;
import software.amazon.awssdk.services.sqs.model.ChangeMessageVisibilityRequest;
import software.amazon.awssdk.services.sqs.model.DeleteMessageRequest;
import software.amazon.awssdk.services.sqs.model.ReceiveMessageRequest;
import software.amazon.awssdk.services.sqs.model.SendMessageRequest;

import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.UUID;

/**
 * SQS Standard adapter. Configure a redrive policy and DLQ on the AWS queue.
 * SQS or an ambiguous publish response may produce duplicate logical IDs;
 * this is intentional and is handled by the database's message claim.
 */
public final class SqsMessageQueue implements MessageQueue {
    private static final Logger log = LoggerFactory.getLogger(SqsMessageQueue.class);
    private final SqsClient client;
    private final String queueUrl;
    private final ObjectMapper mapper;
    private final int visibilitySeconds;

    public SqsMessageQueue(SqsClient client, String queueUrl, ObjectMapper mapper) {
        this(client, queueUrl, mapper, Duration.ofSeconds(120));
    }

    public SqsMessageQueue(SqsClient client, String queueUrl, ObjectMapper mapper,
                           Duration visibilityTimeout) {
        this.client = Objects.requireNonNull(client, "client");
        if (queueUrl == null || queueUrl.isBlank()) {
            throw new IllegalArgumentException("queueUrl must not be blank");
        }
        if (queueUrl.endsWith(".fifo")) {
            throw new IllegalArgumentException("This adapter requires an SQS Standard queue");
        }
        this.queueUrl = queueUrl;
        this.mapper = Objects.requireNonNull(mapper, "mapper");
        this.visibilitySeconds = seconds(visibilityTimeout, 43_200, false, "visibilityTimeout");
    }

    @Override
    public void publish(UUID messageId) {
        Objects.requireNonNull(messageId, "messageId");
        final String body;
        try {
            body = mapper.writeValueAsString(Map.of("messageId", messageId.toString()));
        } catch (JsonProcessingException error) {
            throw new IllegalStateException("Cannot serialize internal message ID", error);
        }
        client.sendMessage(SendMessageRequest.builder()
                .queueUrl(queueUrl).messageBody(body).build());
    }

    @Override
    public List<Delivery> receive(int maximum, Duration wait) {
        if (maximum < 1) {
            throw new IllegalArgumentException("maximum must be positive");
        }
        Objects.requireNonNull(wait, "wait");
        Duration cappedWait = wait.compareTo(Duration.ofSeconds(20)) > 0
                ? Duration.ofSeconds(20) : wait;
        var response = client.receiveMessage(ReceiveMessageRequest.builder()
                .queueUrl(queueUrl)
                .maxNumberOfMessages(Math.min(maximum, 10))
                .waitTimeSeconds(seconds(cappedWait, 20, true, "wait"))
                .visibilityTimeout(visibilitySeconds).build());
        List<Delivery> deliveries = new ArrayList<>(response.messages().size());
        for (var message : response.messages()) {
            try {
                JsonNode body = mapper.readTree(message.body());
                if (body == null || !body.isObject() || !body.path("messageId").isTextual()) {
                    throw new IllegalArgumentException("Missing messageId");
                }
                String rawId = body.get("messageId").textValue();
                UUID id = UUID.fromString(rawId);
                if (!id.toString().equalsIgnoreCase(rawId)) {
                    throw new IllegalArgumentException("Non-canonical UUID");
                }
                deliveries.add(new Delivery(id, message.receiptHandle()));
            } catch (JsonProcessingException | IllegalArgumentException error) {
                // Leave poison messages unacknowledged so SQS's redrive policy
                // moves them to the DLQ. Never log payloads or receipt handles.
                log.warn("Ignoring malformed SQS envelope {}; awaiting configured DLQ redrive",
                        message.messageId());
            }
        }
        return List.copyOf(deliveries);
    }

    @Override
    public void acknowledge(Delivery delivery) {
        Objects.requireNonNull(delivery, "delivery");
        client.deleteMessage(DeleteMessageRequest.builder()
                .queueUrl(queueUrl).receiptHandle(delivery.receipt()).build());
    }

    @Override
    public void postpone(Delivery delivery, Duration delay) {
        Objects.requireNonNull(delivery, "delivery");
        client.changeMessageVisibility(ChangeMessageVisibilityRequest.builder()
                .queueUrl(queueUrl).receiptHandle(delivery.receipt())
                .visibilityTimeout(seconds(delay, 43_200, true, "delay")).build());
    }

    private static int seconds(Duration value, int maxSeconds, boolean allowZero, String name) {
        Objects.requireNonNull(value, name);
        if (value.isNegative() || (!allowZero && value.isZero())
                || value.compareTo(Duration.ofSeconds(maxSeconds)) > 0) {
            throw new IllegalArgumentException(name + " outside supported duration range");
        }
        // SQS visibility and long-poll values are integral seconds; round up
        // so sub-second delays never accidentally become immediately visible.
        return Math.toIntExact(value.getSeconds() + (value.getNano() == 0 ? 0 : 1));
    }
}
