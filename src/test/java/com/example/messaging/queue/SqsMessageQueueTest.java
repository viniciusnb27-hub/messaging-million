package com.example.messaging.queue;

import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import software.amazon.awssdk.services.sqs.SqsClient;
import software.amazon.awssdk.services.sqs.model.ChangeMessageVisibilityRequest;
import software.amazon.awssdk.services.sqs.model.ChangeMessageVisibilityResponse;
import software.amazon.awssdk.services.sqs.model.DeleteMessageRequest;
import software.amazon.awssdk.services.sqs.model.DeleteMessageResponse;
import software.amazon.awssdk.services.sqs.model.Message;
import software.amazon.awssdk.services.sqs.model.ReceiveMessageRequest;
import software.amazon.awssdk.services.sqs.model.ReceiveMessageResponse;
import software.amazon.awssdk.services.sqs.model.SendMessageRequest;
import software.amazon.awssdk.services.sqs.model.SendMessageResponse;

import java.lang.reflect.InvocationHandler;
import java.lang.reflect.Method;
import java.lang.reflect.Proxy;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;

import static org.junit.jupiter.api.Assertions.*;

class SqsMessageQueueTest {
    private static final String URL = "https://sqs.us-east-1.amazonaws.com/123456789012/outbound";
    private final FakeSqs fake = new FakeSqs();
    private final SqsClient client = fake.client;
    private final ObjectMapper mapper = new ObjectMapper();
    private final SqsMessageQueue queue = new SqsMessageQueue(client, URL, mapper);

    @Test
    void publishesOnlyCanonicalLogicalId() throws Exception {
        UUID id = UUID.randomUUID();
        queue.publish(id);
        assertEquals(1, fake.sent.size());
        var request = fake.sent.getFirst();
        assertEquals(URL, request.queueUrl());
        var body = mapper.readTree(request.messageBody());
        assertEquals(1, body.size());
        assertEquals(id.toString(), body.get("messageId").asText());
        assertNull(request.messageGroupId());
    }

    @Test
    void receivesValidMessagesAndLeavesMalformedBodiesForDlqRedrive() {
        UUID id = UUID.randomUUID();
        fake.receiveResponse = ReceiveMessageResponse.builder().messages(
                        Message.builder().messageId("bad-json").body("not-json")
                                .receiptHandle("poison-1").build(),
                        Message.builder().messageId("missing-id").body("{}")
                                .receiptHandle("poison-2").build(),
                        Message.builder().messageId("bad-uuid").body("{\"messageId\":\"1-1-1-1-1\"}")
                                .receiptHandle("poison-3").build(),
                        Message.builder().messageId("valid-id")
                                .body("{\"messageId\":\"" + id + "\"}")
                                .receiptHandle("valid-receipt").build()).build();
        var result = queue.receive(200, Duration.ofSeconds(30));
        assertEquals(1, result.size());
        assertEquals(new Delivery(id, "valid-receipt"), result.getFirst());
        assertEquals(1, fake.received.size());
        var request = fake.received.getFirst();
        assertEquals(10, request.maxNumberOfMessages());
        assertEquals(20, request.waitTimeSeconds());
        assertEquals(120, request.visibilityTimeout());
        assertTrue(fake.deleted.isEmpty());
    }

    @Test
    void acknowledgesAndPostponesWithCurrentReceipt() {
        var delivery = new Delivery(UUID.randomUUID(), "current-receipt");
        queue.acknowledge(delivery);
        queue.postpone(delivery, Duration.ofMillis(250));
        assertEquals(1, fake.deleted.size());
        var delete = fake.deleted.getFirst();
        assertEquals(URL, delete.queueUrl());
        assertEquals("current-receipt", delete.receiptHandle());
        assertEquals(1, fake.visibilityChanges.size());
        var visibility = fake.visibilityChanges.getFirst();
        assertEquals(1, visibility.visibilityTimeout());
        assertEquals("current-receipt", visibility.receiptHandle());
    }

    @Test
    void propagatesTransportFailureSoOutboxIsNotMarkedPublished() {
        fake.sendFailure = new IllegalStateException("network failure");
        assertThrows(IllegalStateException.class, () -> queue.publish(UUID.randomUUID()));
    }

    @Test
    void rejectsUnsupportedQueueTypeAndDurations() {
        assertThrows(IllegalArgumentException.class,
                () -> new SqsMessageQueue(client, URL + ".fifo", mapper));
        assertThrows(IllegalArgumentException.class,
                () -> new SqsMessageQueue(client, URL, mapper, Duration.ZERO));
        assertThrows(IllegalArgumentException.class,
                () -> queue.receive(0, Duration.ZERO));
        assertThrows(IllegalArgumentException.class,
                () -> queue.postpone(new Delivery(UUID.randomUUID(), "x"), Duration.ofHours(13)));
    }

    /** Captures SDK calls without JVM instrumentation, AWS credentials or network access. */
    private static final class FakeSqs implements InvocationHandler {
        final SqsClient client = (SqsClient) Proxy.newProxyInstance(
                SqsClient.class.getClassLoader(), new Class<?>[]{SqsClient.class}, this);
        final List<SendMessageRequest> sent = new ArrayList<>();
        final List<ReceiveMessageRequest> received = new ArrayList<>();
        final List<DeleteMessageRequest> deleted = new ArrayList<>();
        final List<ChangeMessageVisibilityRequest> visibilityChanges = new ArrayList<>();
        ReceiveMessageResponse receiveResponse = ReceiveMessageResponse.builder().build();
        RuntimeException sendFailure;

        @Override
        public Object invoke(Object proxy, Method method, Object[] args) {
            return switch (method.getName()) {
                case "sendMessage" -> {
                    sent.add((SendMessageRequest) args[0]);
                    if (sendFailure != null) throw sendFailure;
                    yield SendMessageResponse.builder().messageId("sdk-id").build();
                }
                case "receiveMessage" -> {
                    received.add((ReceiveMessageRequest) args[0]);
                    yield receiveResponse;
                }
                case "deleteMessage" -> {
                    deleted.add((DeleteMessageRequest) args[0]);
                    yield DeleteMessageResponse.builder().build();
                }
                case "changeMessageVisibility" -> {
                    visibilityChanges.add((ChangeMessageVisibilityRequest) args[0]);
                    yield ChangeMessageVisibilityResponse.builder().build();
                }
                case "serviceName" -> "sqs";
                case "close" -> null;
                case "toString" -> "FakeSqsClient";
                case "hashCode" -> System.identityHashCode(proxy);
                case "equals" -> proxy == args[0];
                default -> throw new UnsupportedOperationException(method.getName());
            };
        }
    }
}
