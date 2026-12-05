import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import {
  activationSpec,
  activatePatientRegistration,
} from "../../scripts/patient-registration-activation.mjs";

const spec = {
  empresaId: "a1111111-1111-4111-8111-111111111111",
  productId: "a2222222-2222-4222-8222-222222222222",
  deviceId: "a3333333-3333-4333-8333-333333333333",
  actorUserId: "a4444444-4444-4444-8444-444444444444",
  authorizationReference: "owner-approved-synthetic-test",
  reason: "Isolated synthetic patient registration channel",
};
const env = {
  RELEASE_SHA: "a".repeat(40),
  PATIENT_REGISTRATION_CONFIRMATION: "ENABLE_PATIENT_SELF_REGISTRATION_OTP",
  PATIENT_REGISTRATION_SPEC: JSON.stringify(spec),
  SUPABASE_ACCESS_TOKEN: "synthetic-management-test-placeholder",
};
const secretNames = [
  "EVA_PATIENT_SELF_REGISTRATION_CHALLENGE_SECRET",
  "EVA_PATIENT_SELF_REGISTRATION_IDENTITY_HMAC_SECRET",
];

test("activation rejects missing confirmation, invalid identifiers and extra fields", () => {
  assert.throws(() => activationSpec({ ...env, PATIENT_REGISTRATION_CONFIRMATION: "" }));
  assert.throws(() => activationSpec({ ...env, RELEASE_SHA: "main" }));
  for (const bad of [
    { ...spec, deviceId: "wrong" },
    { ...spec, secret: "not allowed" },
    { ...spec, reason: "" },
  ])
    assert.throws(() => activationSpec({ ...env, PATIENT_REGISTRATION_SPEC: JSON.stringify(bad) }));
});

const oldConfigurationKey = `patient-registration-sender:${"b".repeat(40)}`;
const configurationResult = {
  outcome: "READY",
  externalEffects: false,
  empresaId: spec.empresaId,
  productId: spec.productId,
  deviceId: spec.deviceId,
  agentId: "a5555555-5555-4555-8555-555555555555",
  provider: "uazapi",
};

function mockApi({ ready = true, existing = true, commands = [] } = {}) {
  const calls = [];
  let inventory = existing
    ? secretNames.map((name) => ({ name, value: "digest-not-plaintext" }))
    : [];
  const fetcher = async (url, options) => {
    const body = options.body === undefined ? undefined : JSON.parse(options.body);
    let jsonCalls = 0;
    calls.push({ url, method: options.method, body });
    let data;
    if (url.includes("/api-keys?"))
      data = [{ name: "service_role", api_key: "synthetic-test-service-role-not-a-real-key" }];
    else if (url.includes("/rest/v1/eva_commands?")) data = commands;
    else if (url.includes("/rpc/"))
      data = { outcome: ready ? "READY" : "NOT_READY", externalEffects: false };
    else if (options.method === "POST") {
      inventory = [...inventory, ...body];
      data = {};
    } else data = inventory;
    return {
      ok: true,
      status: 200,
      json: async () => {
        jsonCalls += 1;
        return data;
      },
      get jsonCalls() {
        return jsonCalls;
      },
    };
  };
  return { fetcher, calls };
}

test("preserves existing secrets, audits exact sender and enables only self-registration flags", async () => {
  const mock = mockApi();
  const receipt = await activatePatientRegistration(env, mock.fetcher);
  assert.equal(receipt.missingKeysCreated, 0);
  assert.equal(receipt.realDeliveryProven, false);
  const rpc = mock.calls.find((call) => call.url.includes("/rpc/"));
  assert.equal(rpc.body.p_device_id, spec.deviceId);
  assert.equal(rpc.body.p_authorization_reference, spec.authorizationReference);
  assert.equal(rpc.body.p_idempotency_key, `patient-registration-sender:${env.RELEASE_SHA}`);
  assert.equal(receipt.configurationReplayed, false);
  const commandRead = mock.calls.find((call) => call.url.includes("/rest/v1/eva_commands?"));
  const commandUrl = new URL(commandRead.url);
  assert.equal(commandUrl.searchParams.get("empresa_id"), `eq.${spec.empresaId}`);
  assert.equal(commandUrl.searchParams.get("product_id"), `eq.${spec.productId}`);
  assert.equal(commandUrl.searchParams.get("actor_user_id"), `eq.${spec.actorUserId}`);
  assert.equal(commandUrl.searchParams.get("status"), "eq.EXECUTED");
  assert.equal(commandUrl.searchParams.get("external_effect"), "eq.false");
  assert.equal(commandUrl.searchParams.get("limit"), "2");
  const writes = mock.calls.filter(
    (call) => call.method === "POST" && call.url.endsWith("/secrets"),
  );
  assert.equal(writes.length, 1);
  assert.deepEqual(
    writes[0].body.map((entry) => entry.name),
    ["EVA_PATIENT_SELF_REGISTRATION_ENABLED", "EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED"],
  );
});

test("empty successful secret write body is ignored and an exact prior command key is replayed", async () => {
  const commands = [
    {
      idempotency_key: oldConfigurationKey,
      payload: {
        deviceId: spec.deviceId,
        authorizationReference: spec.authorizationReference.trim(),
        reason: spec.reason.trim(),
      },
      result: configurationResult,
    },
  ];
  const mock = mockApi({ commands });
  let secretWriteJsonCalls = 0;
  const fetcher = async (url, options) => {
    const response = await mock.fetcher(url, options);
    if (options.method === "POST" && url.endsWith("/secrets")) {
      return {
        ok: true,
        status: 204,
        json: async () => {
          secretWriteJsonCalls += 1;
          throw new Error("must not parse a successful write response");
        },
      };
    }
    return response;
  };
  const receipt = await activatePatientRegistration(env, fetcher);
  assert.equal(secretWriteJsonCalls, 0);
  assert.equal(receipt.configurationReplayed, true);
  const rpc = mock.calls.find((call) => call.url.includes("/rpc/"));
  assert.equal(rpc.body.p_idempotency_key, oldConfigurationKey);
  assert.equal(env.RELEASE_SHA, "a".repeat(40));
});

test("ambiguous or conflicting prior configuration fails closed before RPC and secret writes", async (t) => {
  const matching = {
    idempotency_key: oldConfigurationKey,
    payload: {
      deviceId: spec.deviceId,
      authorizationReference: spec.authorizationReference.trim(),
      reason: spec.reason.trim(),
    },
    result: configurationResult,
  };
  const cases = [
    ["ambiguous", [matching, matching], /configuration_ambiguous/],
    [
      "payload mismatch",
      [{ ...matching, payload: { ...matching.payload, reason: "conflicting reason" } }],
      /configuration_conflict/,
    ],
    [
      "result metadata mismatch",
      [
        {
          ...matching,
          result: { ...configurationResult, empresaId: "a6666666-6666-4666-8666-666666666666" },
        },
      ],
      /configuration_conflict/,
    ],
    [
      "key format mismatch",
      [{ ...matching, idempotency_key: "patient-registration-sender:bad" }],
      /configuration_conflict/,
    ],
  ];
  for (const [name, commands, error] of cases) {
    await t.test(name, async () => {
      const mock = mockApi({ commands });
      await assert.rejects(activatePatientRegistration(env, mock.fetcher), error);
      assert.ok(!mock.calls.some((call) => call.url.includes("/rpc/")));
      assert.ok(
        !mock.calls.some((call) => call.method === "POST" && call.url.endsWith("/secrets")),
      );
    });
  }
});

test("creates only missing cryptographic keys and masks generated secrets", async () => {
  const mock = mockApi({ existing: false });
  const masked = [];
  const receipt = await activatePatientRegistration(env, mock.fetcher, (value) =>
    masked.push(value),
  );
  assert.equal(receipt.missingKeysCreated, 2);
  const created = mock.calls.find(
    (call) => call.method === "POST" && call.url.endsWith("/secrets"),
  ).body;
  for (const name of secretNames) {
    const entry = created.find((entry) => entry.name === name);
    assert.match(entry.value, /^[a-f0-9]{96}$/);
    assert.ok(masked.includes(entry.value));
    assert.ok(!JSON.stringify(receipt).includes(entry.value));
  }
});

test("unready sender prevents flags and API errors never leak response body or credentials", async () => {
  const mock = mockApi({ ready: false });
  await assert.rejects(activatePatientRegistration(env, mock.fetcher), /sender_not_ready/);
  assert.ok(!mock.calls.some((call) => call.method === "POST" && call.url.endsWith("/secrets")));
  await assert.rejects(
    activatePatientRegistration(env, async () => {
      throw new Error(env.SUPABASE_ACCESS_TOKEN);
    }),
    (error) => error.message === "patient_registration_api_unavailable",
  );
  await assert.rejects(
    activatePatientRegistration(env, async () => ({
      ok: true,
      json: async () => {
        throw new Error(env.SUPABASE_ACCESS_TOKEN);
      },
    })),
    (error) => error.message === "patient_registration_api_response_invalid",
  );
});

test("malformed JSON from configuration GET or RPC stays sanitized", async (t) => {
  for (const target of ["/rest/v1/eva_commands?", "/rpc/"]) {
    await t.test(target, async () => {
      const mock = mockApi();
      await assert.rejects(
        activatePatientRegistration(env, async (url, options) => {
          if (url.includes(target))
            return {
              ok: true,
              status: 200,
              json: async () => {
                throw new Error("sensitive body");
              },
            };
          return mock.fetcher(url, options);
        }),
        (error) => error.message === "patient_registration_api_response_invalid",
      );
    });
  }
});

test("preparation preserves disabled delivery until the matching release is healthy", async () => {
  const mock = mockApi({ existing: false });
  const receipt = await activatePatientRegistration(
    { ...env, PATIENT_REGISTRATION_PREPARE_ONLY: "true" },
    mock.fetcher,
  );
  assert.equal(receipt.selfRegistrationDeliveryEnabled, false);
  const writes = mock.calls.filter(
    (call) => call.method === "POST" && call.url.endsWith("/secrets"),
  );
  assert.equal(writes.length, 1);
  assert.deepEqual(
    writes[0].body.map((entry) => entry.name),
    secretNames,
  );
});

test("workflow keeps activation owner-gated, certified, scoped and after healthy deployment", () => {
  const source = readFileSync(".github/workflows/deploy-production.yml", "utf8");
  assert.ok(source.includes("ENABLE_PATIENT_SELF_REGISTRATION_OTP"));
  assert.ok(source.includes("patient-main-certification.json"));
  const validate = source.indexOf(
    "Validate patient activation data before any production mutation",
  );
  const migrations = source.indexOf("Reconcile, preview and apply reviewed pending migrations");
  const activate = source.indexOf("Prepare isolated patient sender without enabling delivery");
  const deploy = source.indexOf("- name: Deploy immutable frontend and matching scheduler");
  assert.ok(validate < migrations && migrations < activate && activate < deploy);
  const enable = source.indexOf(
    "Enable patient registration OTP only after the matching release is healthy",
  );
  assert.ok(deploy < enable);
  assert.ok(
    source.includes(
      "inputs.activate_patient_registration && steps.deploy_application.outcome == 'success'",
    ),
  );
  assert.ok(source.includes("EVA_PATIENT_FIRST_ACCESS_OTP_WORKER_INTERVAL_MS=60000"));
  assert.ok(source.includes('test "${{ inputs.apply_migrations }}" = true'));
});
