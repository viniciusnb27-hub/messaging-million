package com.example.messaging;

import com.example.messaging.gateway.*;
import com.example.messaging.queue.*;
import com.example.messaging.store.MessageStore;
import com.example.messaging.pilot.*;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.context.annotation.Bean;
import org.springframework.boot.autoconfigure.condition.ConditionalOnExpression;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.boot.sql.init.dependency.DependsOnDatabaseInitialization;
import software.amazon.awssdk.regions.Region;
import software.amazon.awssdk.services.sqs.SqsClient;
import java.net.URI;
import java.time.Duration;

@org.springframework.context.annotation.Configuration
public class Configuration {
    public static final String DEVELOPMENT_KEY = "local-development-key-change-before-deploy";
    @Bean MessageStore messageStore(JdbcTemplate jdbc, ObjectMapper mapper) { return new MessageStore(jdbc, mapper); }
    @Bean PilotPolicy pilotPolicy(Environment e) { return PilotPolicy.from(e); }
    @Bean @DependsOnDatabaseInitialization
    PilotBudget pilotBudget(JdbcTemplate jdbc, PilotPolicy policy) {
        var budget = new PilotBudget(jdbc);
        if (policy.enabled()) budget.initialize(policy.campaignId(), policy.maxRequests());
        return budget;
    }
    @Bean
    @ConditionalOnExpression("'${messaging.mode:mock}' != 'twilio-rcs'")
    ProviderGateway gateway(Environment e, ObjectMapper mapper, MessageStore store,
                                  PilotPolicy policy, PilotBudget budget) {
        String mode = e.getRequiredProperty("messaging.mode");
        if (mode.equals("mock")) return new MockGateway();
        if (!mode.equals("meta")) throw new IllegalArgumentException("MESSAGING_MODE must be mock or meta");
        if (!e.getProperty("messaging.live-enabled", Boolean.class, false))
            throw new IllegalArgumentException("Real sending requires LIVE_SEND_ENABLED=true");
        String apiKey = e.getRequiredProperty("messaging.api-key");
        if (apiKey.equals(DEVELOPMENT_KEY) || apiKey.length() < 32)
            throw new IllegalArgumentException("Live mode requires a unique APP_API_KEY of at least 32 characters");
        if (!e.getRequiredProperty("messaging.queue-mode").equals("sqs"))
            throw new IllegalArgumentException("Live mode requires durable SQS transport");
        required(e,"messaging.meta.app-secret"); required(e,"messaging.meta.verify-token");
        ProviderGateway provider = new MetaGateway(mapper, URI.create("https://graph.facebook.com"),
                required(e,"messaging.meta.api-version"), required(e,"messaging.meta.phone-number-id"),
                required(e,"messaging.meta.access-token"), e.getRequiredProperty("messaging.meta.path"),
                Duration.ofSeconds(e.getRequiredProperty("messaging.meta.request-timeout-seconds",Integer.class)));
        return policy.enabled() ? new GuardedPilotGateway(provider, store, mapper, policy, budget) : provider;
    }
    private String required(Environment e,String name) {
        String value=e.getRequiredProperty(name);
        if(value.isBlank()) throw new IllegalArgumentException("Missing configuration: "+name);
        return value;
    }
    @Bean MessageQueue messageQueue(Environment e, ObjectMapper mapper) {
        Duration visibility=Duration.ofSeconds(e.getRequiredProperty("messaging.visibility-seconds",Integer.class));
        return switch(e.getRequiredProperty("messaging.queue-mode")) {
            case "local" -> new LocalMessageQueue(visibility);
            case "sqs" -> new SqsMessageQueue(SqsClient.builder()
                    .region(Region.of(e.getRequiredProperty("messaging.aws-region")))
                    .overrideConfiguration(c -> c.apiCallTimeout(Duration.ofSeconds(45))
                            .apiCallAttemptTimeout(Duration.ofSeconds(25)))
                    .build(), required(e,"messaging.queue-url"), mapper, visibility);
            default -> throw new IllegalArgumentException("QUEUE_MODE must be local or sqs");
        };
    }
}
