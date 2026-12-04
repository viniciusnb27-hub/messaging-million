package com.example.messaging.rcs;

import com.example.messaging.Configuration;
import com.example.messaging.gateway.ProviderGateway;
import com.example.messaging.gateway.TwilioRcsGateway;
import com.example.messaging.store.MessageStore;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.boot.sql.init.dependency.DependsOnDatabaseInitialization;
import org.springframework.context.annotation.Bean;
import org.springframework.core.env.Environment;
import org.springframework.jdbc.core.JdbcTemplate;

import java.net.URI;
import java.time.Duration;

@org.springframework.context.annotation.Configuration
public class RcsConfiguration {
    public static final String MODE = "twilio-rcs";
    public static final String CALLBACK_PATH = "/webhooks/twilio/rcs";

    @Bean
    @DependsOnDatabaseInitialization
    public RcsPilot rcsPilot(JdbcTemplate jdbc, Environment environment, ObjectMapper mapper) {
        var pilot = new RcsPilot(jdbc, environment, mapper);
        pilot.initialize();
        return pilot;
    }

    @Bean
    @ConditionalOnProperty(name = "messaging.mode", havingValue = MODE)
    public ProviderGateway rcsGateway(Environment environment, ObjectMapper mapper,
                                      MessageStore store, RcsPilot pilot) {
        if (!environment.getProperty("messaging.live-enabled", Boolean.class, false))
            throw new IllegalArgumentException("Real sending requires LIVE_SEND_ENABLED=true");
        String key = required(environment, "messaging.api-key");
        if (key.length() < 32 || key.equals(Configuration.DEVELOPMENT_KEY))
            throw new IllegalArgumentException("Live RCS requires a unique APP_API_KEY of at least 32 characters");
        if (!"sqs".equals(environment.getProperty("messaging.queue-mode")))
            throw new IllegalArgumentException("Live RCS requires durable SQS transport");

        var provider = new TwilioRcsGateway(mapper, URI.create("https://api.twilio.com"),
                required(environment, "messaging.rcs.account-sid"),
                required(environment, "messaging.rcs.auth-token"),
                required(environment, "messaging.rcs.sender"), callbackBase(environment),
                Duration.ofSeconds(environment.getRequiredProperty("messaging.rcs.request-timeout-seconds", Integer.class)));
        // The wrapper also checks the stored channel when the optional pilot ceiling is disabled.
        return new GuardedRcsGateway(provider, store, mapper, pilot);
    }

    public static URI callbackBase(Environment environment) {
        final URI uri;
        try { uri = URI.create(required(environment, "messaging.rcs.status-callback-url")); }
        catch (IllegalArgumentException invalid) { throw new IllegalArgumentException("Invalid RCS status callback URL"); }
        if (!"https".equals(uri.getScheme()) || uri.getHost() == null || uri.getUserInfo() != null
                || uri.getRawQuery() != null || uri.getFragment() != null
                || !CALLBACK_PATH.equals(uri.getRawPath()))
            throw new IllegalArgumentException("RCS callback must be a public HTTPS URL ending in " + CALLBACK_PATH + " without a query");
        return uri;
    }

    public static String required(Environment environment, String name) {
        String value = environment.getProperty(name);
        if (value == null || value.isBlank()) throw new IllegalArgumentException("Missing configuration: " + name);
        return value;
    }
}
