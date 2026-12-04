package com.example.messaging;

import com.example.messaging.gateway.MetaGateway;
import com.example.messaging.gateway.MockGateway;
import com.example.messaging.pilot.GuardedPilotGateway;
import com.example.messaging.pilot.PilotBudget;
import com.example.messaging.pilot.PilotPolicy;
import com.example.messaging.store.MessageStore;
import com.fasterxml.jackson.databind.ObjectMapper;
import org.junit.jupiter.api.Test;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.DriverManagerDataSource;
import org.springframework.mock.env.MockEnvironment;

import static org.junit.jupiter.api.Assertions.*;

class PilotConfigurationTest {
    private final Configuration configuration = new Configuration();
    private final ObjectMapper mapper = new ObjectMapper();
    // Constructors only: this deliberately unreachable datasource is never used.
    private final JdbcTemplate jdbc = new JdbcTemplate(
            new DriverManagerDataSource("jdbc:postgresql://127.0.0.1:1/not-used"));
    private final MessageStore store = new MessageStore(jdbc, mapper);
    private final PilotBudget budget = new PilotBudget(jdbc);

    @Test
    void mockStillUsesTheMockProviderAndIgnoresPilotConfiguration() {
        var environment = new MockEnvironment().withProperty("messaging.mode", "mock")
                .withProperty("messaging.meta.pilot.enabled", "invalid-boolean")
                .withProperty("messaging.meta.pilot.recipients", "invalid")
                .withProperty("messaging.meta.pilot.max-requests", "invalid-integer");
        PilotPolicy policy = configuration.pilotPolicy(environment);

        assertFalse(policy.enabled());
        assertInstanceOf(MockGateway.class, configuration.gateway(environment, mapper, null, policy, null));
        assertNotNull(configuration.pilotBudget(jdbc, policy), "Disabled pilot must not access a budget table");
    }

    @Test
    void validLiveConfigurationWrapsMetaWithoutMakingAnyExternalRequest() {
        var environment = validLiveEnvironment();
        assertInstanceOf(GuardedPilotGateway.class,
                configuration.gateway(environment, mapper, store, PilotPolicy.from(environment), budget));
    }

    @Test
    void explicitPilotOptOutKeepsTheExistingLiveGates() {
        var environment = validLiveEnvironment().withProperty("messaging.meta.pilot.enabled", "false");
        PilotPolicy policy = PilotPolicy.from(environment);
        assertInstanceOf(MetaGateway.class, configuration.gateway(environment, mapper, store, policy, budget));

        environment.withProperty("messaging.live-enabled", "false");
        assertThrows(IllegalArgumentException.class,
                () -> configuration.gateway(environment, mapper, store, policy, budget));
    }

    @Test
    void liveFlagStrongApiKeyDurableQueueAndWebhookSecretsRemainRequired() {
        assertRejected("messaging.live-enabled", "false");
        assertRejected("messaging.api-key", Configuration.DEVELOPMENT_KEY);
        assertRejected("messaging.api-key", "short");
        assertRejected("messaging.queue-mode", "local");
        assertRejected("messaging.meta.app-secret", "");
        assertRejected("messaging.meta.verify-token", "");
        assertRejected("messaging.meta.access-token", "");
        assertRejected("messaging.meta.api-version", "");
        assertRejected("messaging.meta.phone-number-id", "");
    }

    private void assertRejected(String name, String value) {
        var environment = validLiveEnvironment().withProperty(name, value);
        assertThrows(IllegalArgumentException.class,
                () -> configuration.gateway(environment, mapper, store, PilotPolicy.from(environment), budget), name);
    }

    private MockEnvironment validLiveEnvironment() {
        return new MockEnvironment()
                .withProperty("messaging.mode", "meta")
                .withProperty("messaging.live-enabled", "true")
                .withProperty("messaging.queue-mode", "sqs")
                .withProperty("messaging.api-key", "test-key-only-not-a-real-secret-1234567890")
                .withProperty("messaging.meta.app-secret", "test-app-secret")
                .withProperty("messaging.meta.verify-token", "test-verify-token")
                .withProperty("messaging.meta.access-token", "test-access-token")
                .withProperty("messaging.meta.api-version", "v99.0")
                .withProperty("messaging.meta.phone-number-id", "123456")
                .withProperty("messaging.meta.path", "/messages")
                .withProperty("messaging.meta.request-timeout-seconds", "2")
                .withProperty("messaging.meta.pilot.campaign-id", "configuration-pilot")
                .withProperty("messaging.meta.pilot.recipients", "+19995550001")
                .withProperty("messaging.meta.pilot.template-name", "pilot_notice")
                .withProperty("messaging.meta.pilot.template-language", "en_US");
    }
}
