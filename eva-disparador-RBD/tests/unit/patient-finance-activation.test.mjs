import test from "node:test";
import assert from "node:assert/strict";
import {
  SCOPE,
  PROJECT,
  SUSPENSION_MODES,
  activationPlan,
  clinicSuspensionDecision,
  fingerprint,
  parseRuntime,
  patchRuntime,
  runActivation,
} from "../../scripts/lib/patient-finance-activation.mjs";
import {
  PRODUCTION_PATHS,
  REPO,
  readBoundedJson,
  verifiedWorkflowOperator,
  edgeDeploymentStillCurrent,
  localCommandFailure,
  scopedEdgeDeploymentProof,
  suspensionInput,
  verifyAsaasReadOnly,
} from "../../scripts/patient-finance-activation.mjs";
import fs from "node:fs";

const sha = "a".repeat(40);
const hookToken = "synthetic-hook-fixture-material-only";
const runtime = () => ({
  SUPABASE_URL: `https://${PROJECT}.supabase.co`,
  UNRELATED: "preserve-me",
  EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify([
    {
      empresaId: SCOPE.empresaId,
      accountRef: "account-fixture",
      environment: "production",
      token: hookToken,
      enabled: false,
    },
  ]),
});
const text = (values) =>
  Object.entries(values)
    .map(([key, value]) => `${key}=${value}`)
    .join("\n") + "\n";
const provider = () => ({
  blockers: [],
  accountRef: "account-fixture",
  webhookTokenHash: fingerprint(hookToken),
});
function harness() {
  let current = text(runtime());
  let inventory = {
    EVA_ASAAS_WEBHOOK_CONNECTIONS: fingerprint(runtime().EVA_ASAAS_WEBHOOK_CONNECTIONS),
  };
  let recovery = null;
  const calls = [];
  const receipts = [];
  const database = {
    databaseReady: true,
    blockers: [],
    legalIdentityHash: "a".repeat(64),
    cnpj: "12345678000199",
  };
  const io = {
    verifyRelease: async () => {},
    readRuntime: async () => current,
    readDatabase: async () => structuredClone(database),
    readProvider: async () => provider(),
    readClinicPermission: async () => ({ verified: true }),
    secretInventory: async () => ({ ...inventory }),
    compareAndSwapRuntime: async (expected, next) => {
      assert.equal(expected, fingerprint(current));
      current = next;
      calls.push("host");
    },
    setSecrets: async (values) => {
      for (const [key, value] of Object.entries(values)) inventory[key] = fingerprint(value);
      calls.push("edge");
    },
    reloadRuntime: async (_sha, phase) => calls.push(`reload:${phase}`),
    verifyRuntime: async (_sha, values) => {
      for (const [key, value] of Object.entries(values))
        assert.equal(parseRuntime(current)[key], value);
    },
    receipt: async (value) => receipts.push(structuredClone(value)),
    readRecovery: async () => structuredClone(recovery),
    saveRecovery: async (record) => {
      recovery = structuredClone(record);
    },
    clearRecovery: async () => {
      recovery = null;
    },
  };
  return { io, calls, receipts, database, current: () => current };
}
const options = {
  mode: "activate",
  sha,
  confirmation: "ENABLE_MOBIMEDICAL_FINANCE_ONLY",
  reason: "Owner scoped authorization",
};

test("default mode performs only preflight and redacts generated material", async () => {
  const h = harness();
  const receipt = await runActivation({ sha }, h.io);
  assert.equal(receipt.status, "PREFLIGHT_PASSED");
  assert.equal(receipt.activationProven, false);
  assert.deepEqual(h.calls, []);
  assert.ok(!JSON.stringify(receipt).includes(hookToken));
});
test("missing clinic permission denies before all host and Edge writes", async () => {
  const h = harness();
  h.io.readClinicPermission = async () => ({ verified: false });
  await assert.rejects(runActivation(options, h.io), /preflight_blocked/);
  assert.deepEqual(h.calls, []);
  assert.deepEqual(h.receipts[0].blockers, ["lsx_inactivation_permission_unverified"]);
});

test("clinic credential and origin blockers remain visible, sanitized and unique", async () => {
  const h = harness();
  h.io.readClinicPermission = async () => ({
    verified: false,
    blockers: [
      "clinic_provider_credential_missing",
      "clinic_provider_origin_invalid",
      "clinic_provider_credential_missing",
    ],
  });
  const receipt = await runActivation({ sha }, h.io);
  assert.deepEqual(receipt.blockers, [
    "clinic_provider_credential_missing",
    "clinic_provider_origin_invalid",
    "lsx_inactivation_permission_unverified",
  ]);
  assert.deepEqual(h.calls, []);
  h.io.readClinicPermission = async () => ({
    verified: false,
    blockers: ["token material should never be printed"],
  });
  await assert.rejects(runActivation({ sha }, h.io), /preflight_evidence_invalid/);
});

test("provider JSON reader cancels over-limit streams before retaining the body", async () => {
  let cancelled = false;
  const response = new Response(
    new ReadableStream({
      pull(controller) {
        controller.enqueue(new Uint8Array(33));
      },
      cancel() {
        cancelled = true;
      },
    }),
  );
  await assert.rejects(readBoundedJson(response, 32), /upstream_oversized/);
  assert.equal(cancelled, true);
  assert.deepEqual(await readBoundedJson(new Response('{"ok":true}')), { ok: true });
  await assert.rejects(readBoundedJson(new Response("not-json")), /upstream_invalid/);
});
test("missing billing acknowledgement is a blocker, never created by activation", async () => {
  const h = harness();
  h.database.databaseReady = false;
  h.database.blockers = ["billing_acknowledgement_required"];
  await assert.rejects(runActivation(options, h.io), /preflight_blocked/);
  assert.deepEqual(h.calls, []);
});
test("consumers are verified before checkout and existing unrelated values survive", async () => {
  const h = harness();
  const receipt = await runActivation(options, h.io);
  assert.deepEqual(h.calls, [
    "host",
    "edge",
    "reload:consumers",
    "host",
    "edge",
    "reload:checkout",
  ]);
  assert.equal(parseRuntime(h.current()).UNRELATED, "preserve-me");
  assert.equal(receipt.status, "ACTIVATED");
  assert.equal(receipt.providerWritesInvokedByRunner, false);
  assert.equal(receipt.workerEffectsMayRun, true);
  assert.ok(!JSON.stringify(h.receipts).includes(hookToken));
  const repeated = await runActivation(options, h.io);
  assert.equal(repeated.status, "ACTIVATED");
  assert.equal(h.calls.filter((call) => call === "edge").length, 2);
  assert.equal(h.calls.filter((call) => call.startsWith("reload:")).length, 2);
});

test("durable intent resumes interruption after host staging without rotating the worker secret", async () => {
  const h = harness();
  const normalSet = h.io.setSecrets;
  h.io.setSecrets = async () => {
    throw new Error("simulated interruption");
  };
  await assert.rejects(runActivation(options, h.io), /simulated interruption/);
  const stagedSecret = parseRuntime(h.current()).EVA_ASAAS_INBOX_WORKER_SECRET;
  assert.ok(stagedSecret.length >= 32);
  assert.ok(h.receipts.every((receipt) => receipt.activationProven === false));
  h.io.setSecrets = normalSet;
  assert.equal((await runActivation(options, h.io)).status, "ACTIVATED");
  assert.equal(parseRuntime(h.current()).EVA_ASAAS_INBOX_WORKER_SECRET, stagedSecret);
});

test("runtime readback failure never emits ACTIVATED", async () => {
  const h = harness();
  h.io.verifyRuntime = async () => {
    throw new Error("patient_finance_runtime_readback_failed");
  };
  await assert.rejects(runActivation(options, h.io), /runtime_readback_failed/);
  assert.ok(h.receipts.every((receipt) => receipt.activationProven === false));
  assert.equal(h.calls.includes("reload:checkout"), false);
});

test("unrelated Edge secret drift stops before runtime reload", async () => {
  const h = harness();
  const normalSet = h.io.setSecrets;
  const inventory = h.io.secretInventory;
  let drift = false;
  h.io.setSecrets = async (...args) => {
    await normalSet(...args);
    drift = true;
  };
  h.io.secretInventory = async () => ({
    ...(await inventory()),
    ...(drift ? { UNRELATED: "c".repeat(64) } : {}),
  });
  await assert.rejects(runActivation(options, h.io), /unrelated_secret_drift/);
  assert.equal(h.calls.includes("reload:consumers"), false);
});
test("runtime drift aborts before first write", async () => {
  const h = harness();
  let reads = 0;
  h.io.readRuntime = async () => text({ ...runtime(), ...(reads++ ? { DRIFT: "1" } : {}) });
  await assert.rejects(runActivation(options, h.io), /configuration_drift/);
  assert.deepEqual(h.calls, []);
});
test("catalog or acknowledgement drift aborts before first write", async () => {
  const h = harness();
  let reads = 0;
  h.io.readDatabase = async () => ({ ...h.database, revision: reads++ });
  await assert.rejects(runActivation(options, h.io), /database_drift/);
  assert.deepEqual(h.calls, []);
});
test("existing Edge-only secret is not rotated or overwritten", async () => {
  const h = harness();
  h.io.secretInventory = async () => ({ EVA_ASAAS_INBOX_WORKER_SECRET: "f".repeat(64) });
  await assert.rejects(
    runActivation(options, h.io),
    /^Error: patient_finance_existing_secret_recovery_required_eva_asaas_inbox_worker_secret$/,
  );
  assert.deepEqual(h.calls, []);
});
test("failed Edge readback prevents scheduler and checkout", async () => {
  const h = harness();
  h.io.setSecrets = async () => h.calls.push("edge-failed-readback");
  await assert.rejects(runActivation(options, h.io), /edge_readback_failed/);
  assert.deepEqual(h.calls, ["host", "edge-failed-readback"]);
  assert.equal(h.receipts.at(-1).stages[0].state, "HOST_STAGED");
});
test("other enabled checkout scopes are denied and inactive entries preserved", () => {
  const other = {
    empresaId: "11111111-1111-4111-8111-111111111111",
    productCode: "OTHER",
    enabled: true,
  };
  const values = runtime();
  values.EVA_ASAAS_CHECKOUT_AUTHORIZATIONS = JSON.stringify([other]);
  assert.throws(() => activationPlan(values, provider()), /checkout_scope_conflict/);
  other.enabled = false;
  values.EVA_ASAAS_CHECKOUT_AUTHORIZATIONS = JSON.stringify([other]);
  assert.deepEqual(
    JSON.parse(activationPlan(values, provider())[1].values.EVA_ASAAS_CHECKOUT_AUTHORIZATIONS)[0],
    other,
  );
});
test("multiple production accounts, ambiguous tokens and mismatched scope are denied", () => {
  const values = runtime();
  const entries = JSON.parse(values.EVA_ASAAS_WEBHOOK_CONNECTIONS);
  values.EVA_ASAAS_WEBHOOK_CONNECTIONS = JSON.stringify([
    ...entries,
    { ...entries[0], empresaId: "11111111-1111-4111-8111-111111111111", enabled: true },
  ]);
  assert.throws(() => activationPlan(values, provider()), /connection_ambiguous/);
  assert.throws(
    () => activationPlan(runtime(), { ...provider(), accountRef: "another" }),
    /provider_connection_mismatch/,
  );
});
test("duplicate env values and injected newlines deny", () => {
  assert.throws(() => parseRuntime(text(runtime()) + "UNRELATED=second\n"), /runtime_invalid/);
  assert.throws(
    () => patchRuntime(text(runtime()), { NEW: "bad\nOTHER=true" }),
    /runtime_value_invalid/,
  );
});
test("provider proof is derived from authenticated reads, never caller booleans", async () => {
  const calls = [];
  const get = async (url, headers, method, body) => {
    calls.push(url);
    assert.equal(method, undefined);
    assert.equal(body, undefined);
    assert.ok(headers.access_token);
    if (url.endsWith("/myAccount")) return { id: "account-fixture" };
    if (url.includes("commercialInfo")) return { cpfCnpj: "12.345.678/0001-99" };
    return {
      hasMore: false,
      data: [
        {
          id: "webhook-fixture",
          url: `https://${PROJECT}.supabase.co/functions/v1/asaas-webhook`,
          authToken: hookToken,
          enabled: true,
          interrupted: false,
          events: ["PAYMENT_RECEIVED", "PAYMENT_OVERDUE", "PAYMENT_REFUNDED", "PAYMENT_DELETED"],
        },
      ],
    };
  };
  const result = await verifyAsaasReadOnly(
    runtime(),
    harness().database,
    async () => "synthetic-provider-credential-fixture",
    get,
  );
  assert.deepEqual(result.blockers, []);
  assert.equal(result.webhookTokenProof, "provider_read_match");
  assert.equal(calls.length, 5);
  assert.ok(calls.every((url) => url.startsWith("https://api.asaas.com/v3/")));
  assert.ok(!JSON.stringify(result).includes(hookToken));
  const bad = await verifyAsaasReadOnly(
    runtime(),
    { ...harness().database, cnpj: "99999999000199" },
    async () => "synthetic-provider-credential-fixture",
    get,
  );
  assert.ok(bad.blockers.includes("asaas_legal_identity_mismatch"));
});

// Shape observed in production on 2026-10-18: myAccount.id is null and the
// webhook listing returns authToken null.
function liveShapeAsaas({
  accountRef,
  hookEvents,
  authToken = null,
  wallets,
  number,
  failing = [],
}) {
  return async (url) => {
    if (failing.some((part) => url.includes(part)))
      throw new Error("patient_finance_upstream_http_404");
    if (url.endsWith("/myAccount")) return { id: null, name: "fixture" };
    if (url.includes("commercialInfo")) return { cpfCnpj: "12.345.678/0001-99" };
    if (url.includes("/wallets")) return wallets ?? { hasMore: false, data: [{ id: accountRef }] };
    if (url.includes("/accountNumber"))
      return number ?? { agency: "0001", account: "7338253", accountDigit: "3" };
    return {
      hasMore: false,
      data: [
        {
          id: "webhook-fixture",
          url: `https://${PROJECT}.supabase.co/functions/v1/asaas-webhook`,
          authToken,
          enabled: true,
          interrupted: false,
          events: hookEvents ?? [
            "PAYMENT_CONFIRMED",
            "PAYMENT_RECEIVED",
            "PAYMENT_OVERDUE",
            "PAYMENT_REFUNDED",
            "PAYMENT_DELETED",
          ],
        },
      ],
    };
  };
}

function runtimeWithAccountRef(accountRef) {
  const values = runtime();
  const connections = JSON.parse(values.EVA_ASAAS_WEBHOOK_CONNECTIONS).map((entry) =>
    entry.empresaId === SCOPE.empresaId && entry.environment === "production"
      ? { ...entry, accountRef }
      : entry,
  );
  return { ...values, EVA_ASAAS_WEBHOOK_CONNECTIONS: JSON.stringify(connections) };
}

const credential = async () => "synthetic-provider-credential-fixture";

test("account reference is proven by walletId or conta-dígito when myAccount.id is null", async () => {
  const byNumber = await verifyAsaasReadOnly(
    runtimeWithAccountRef("7338253-3"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture" }),
  );
  assert.deepEqual(byNumber.blockers, []);
  const byWallet = await verifyAsaasReadOnly(
    runtimeWithAccountRef("wallet-fixture"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture" }),
  );
  assert.deepEqual(byWallet.blockers, []);
  const wrong = await verifyAsaasReadOnly(
    runtimeWithAccountRef("9999999-9"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture" }),
  );
  assert.ok(wrong.blockers.includes("asaas_provider_account_reference_unverified"));
});

test("ambiguous wallets or failed optional reads never prove the account", async () => {
  const twoWallets = await verifyAsaasReadOnly(
    runtimeWithAccountRef("wallet-a"),
    harness().database,
    credential,
    liveShapeAsaas({
      accountRef: "wallet-a",
      wallets: { hasMore: false, data: [{ id: "wallet-a" }, { id: "wallet-b" }] },
    }),
  );
  assert.ok(twoWallets.blockers.includes("asaas_provider_account_reference_unverified"));
  const unreadable = await verifyAsaasReadOnly(
    runtimeWithAccountRef("7338253-3"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture", failing: ["/accountNumber", "/wallets"] }),
  );
  assert.ok(unreadable.blockers.includes("asaas_provider_account_reference_unverified"));
});

test("hidden webhook token is recorded, a returned wrong token still blocks", async () => {
  const hidden = await verifyAsaasReadOnly(
    runtimeWithAccountRef("7338253-3"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture" }),
  );
  assert.deepEqual(hidden.blockers, []);
  assert.equal(hidden.webhookTokenProof, "provider_hides_token");
  const wrong = await verifyAsaasReadOnly(
    runtimeWithAccountRef("7338253-3"),
    harness().database,
    credential,
    liveShapeAsaas({ accountRef: "wallet-fixture", authToken: "another-token-fixture-value" }),
  );
  assert.ok(wrong.blockers.includes("asaas_webhook_configuration_unverified"));
});

test("webhook without PAYMENT_OVERDUE and PAYMENT_DELETED stays blocked", async () => {
  // Events active on 2026-10-18 before the owner's change.
  const result = await verifyAsaasReadOnly(
    runtimeWithAccountRef("7338253-3"),
    harness().database,
    credential,
    liveShapeAsaas({
      accountRef: "wallet-fixture",
      hookEvents: [
        "PAYMENT_RECEIVED_IN_CASH_UNDONE",
        "PAYMENT_REFUNDED",
        "PAYMENT_CONFIRMED",
        "PAYMENT_RECEIVED",
      ],
    }),
  );
  assert.ok(result.blockers.includes("asaas_webhook_configuration_unverified"));
});

test("Edge artifact must prove the exact worker advanced in that deployment", () => {
  const prior = {
    slug: "asaas-payment-inbox-worker",
    id: "worker-fixture",
    status: "ACTIVE",
    version: 20,
  };
  assert.equal(scopedEdgeDeploymentProof([prior], [prior]), null);
  assert.deepEqual(scopedEdgeDeploymentProof([prior], [{ ...prior, version: 21 }]), {
    id: prior.id,
    version: 21,
  });
  assert.equal(
    scopedEdgeDeploymentProof([prior], [{ ...prior, version: 21, status: "FAILED" }]),
    null,
  );
  assert.equal(
    scopedEdgeDeploymentProof(
      [prior],
      [
        { ...prior, version: 21 },
        { ...prior, version: 22 },
      ],
    ),
    null,
  );
  assert.equal(
    scopedEdgeDeploymentProof([prior], [{ ...prior, slug: "unrelated", version: 21 }]),
    null,
  );
});

test("an unchanged bundle (CLI 'No change found') still proves the worker", () => {
  const live = {
    slug: "asaas-payment-inbox-worker",
    id: "worker-fixture",
    status: "ACTIVE",
    version: 39,
    ezbr_sha256: "e".repeat(64),
    updated_at: 1792682151650,
  };
  assert.deepEqual(scopedEdgeDeploymentProof([live], [live]), {
    id: live.id,
    version: 39,
    codeHash: live.ezbr_sha256,
    updatedAt: live.updated_at,
  });
  // Same version is only accepted with the same id, hash and updated_at.
  for (const changed of [
    { ezbr_sha256: "f".repeat(64) },
    { updated_at: live.updated_at + 1 },
    { id: "other" },
    { ezbr_sha256: undefined },
  ])
    assert.equal(scopedEdgeDeploymentProof([live], [{ ...live, ...changed }]), null);
});

test("a secret write bumps the worker version without breaking the deploy proof", () => {
  const deployed = {
    slug: "asaas-payment-inbox-worker",
    id: "worker-fixture",
    status: "ACTIVE",
    version: 35,
    ezbr_sha256: "c".repeat(64),
    updated_at: 1792452933529,
  };
  const proof = scopedEdgeDeploymentProof([{ ...deployed, version: 34 }], [deployed]);
  assert.deepEqual(proof, {
    id: deployed.id,
    version: 35,
    codeHash: deployed.ezbr_sha256,
    updatedAt: deployed.updated_at,
  });
  // Supabase secrets POST: version +1, same code and updated_at.
  assert.equal(edgeDeploymentStillCurrent([{ ...deployed, version: 36 }], proof), true);
  assert.equal(edgeDeploymentStillCurrent([deployed], proof), true);
  // A redeploy (new code or new updated_at), older version or other id is drift.
  for (const changed of [
    { ezbr_sha256: "d".repeat(64), version: 36 },
    { updated_at: deployed.updated_at + 1, version: 36 },
    { version: 34 },
    { id: "other" },
    { status: "FAILED" },
  ])
    assert.equal(edgeDeploymentStillCurrent([{ ...deployed, ...changed }], proof), false);
  assert.equal(edgeDeploymentStillCurrent([deployed, deployed], proof), false);
  // Legacy artifacts without the bundle hash keep the exact-version rule.
  const legacy = { id: deployed.id, version: 35 };
  assert.equal(edgeDeploymentStillCurrent([deployed], legacy), true);
  assert.equal(edgeDeploymentStillCurrent([{ ...deployed, version: 36 }], legacy), false);
});

test("local command failures name the program and exit status only", () => {
  assert.equal(
    localCommandFailure("bash", { status: 128, stderr: "secret-material" }),
    "local_command_failed_bash_exit_128",
  );
  assert.equal(localCommandFailure("/usr/bin/gh", {}), "local_command_failed_gh_not_started");
  assert.match(
    `patient_finance_${localCommandFailure("docker", { status: 1 })}`,
    /^patient_finance_[a-z0-9_]+$/,
  );
});

test("production adapter uses the actual release repository and canonical deployment state files", () => {
  assert.equal(REPO, "YattaTecnologiaTI/eva-disparador");
  assert.deepEqual(PRODUCTION_PATHS, {
    runtime: "/opt/evadisparador/production/runtime.env",
    scheduler: "/opt/evadisparador/production/scheduler.env",
    activeRelease: "/opt/evadisparador/production/releases/active-release",
    activeWeb: "/opt/evadisparador/production/releases/active-container",
    activeScheduler: "/opt/evadisparador/production/releases/active-scheduler",
  });
  const deployment = fs.readFileSync(
    new URL("../../scripts/deploy-production-vps.sh", import.meta.url),
    "utf8",
  );
  const verification = fs.readFileSync(
    new URL("../../scripts/verify-production-vps.sh", import.meta.url),
    "utf8",
  );
  for (const basename of ["active-release", "active-container", "active-scheduler"])
    assert.ok(verification.includes(basename));
  for (const basename of ["production/runtime.env", "production/scheduler.env"])
    assert.ok(deployment.includes(basename));
  const workflow = fs.readFileSync(
    new URL("../../.github/workflows/activate-patient-finance.yml", import.meta.url),
    "utf8",
  );
  assert.ok(workflow.includes(`repos/${REPO}/git/ref/heads/main`));
  assert.ok(workflow.includes("environment: production"));
  assert.ok(workflow.includes("group: eva-production"));
});

test("operational actor comes from the live protected workflow identity, owner UUID is only a reference", () => {
  const env = {
    GITHUB_RUN_ID: "100",
    GITHUB_RUN_ATTEMPT: "2",
    GITHUB_ACTOR: "owner-login",
    GITHUB_ACTOR_ID: "200",
    GITHUB_TRIGGERING_ACTOR: "rerun-operator",
    ACTIVATION_OWNER_REFERENCE_ID: "11111111-1111-4111-8111-111111111111",
  };
  const run = {
    id: 100,
    run_attempt: 2,
    repository: { full_name: REPO },
    head_sha: sha,
    head_branch: "main",
    event: "workflow_dispatch",
    path: ".github/workflows/activate-patient-finance.yml",
    status: "in_progress",
    actor: { login: "owner-login", id: 200 },
    triggering_actor: { login: "rerun-operator", id: 300 },
  };
  const operator = verifiedWorkflowOperator(run, env, sha);
  assert.equal(operator.ownerReferenceIsOperatorAuthentication, false);
  assert.deepEqual(operator.triggeringActor, { login: "rerun-operator", id: "300" });
  for (const forged of [
    { ...run, status: "completed" },
    { ...run, event: "push" },
    { ...run, head_sha: "b".repeat(40) },
    { ...run, path: ".github/workflows/deploy-production.yml" },
    { ...run, repository: { full_name: "other/repo" } },
    { ...run, actor: { login: "different", id: 200 } },
    { ...run, triggering_actor: { login: "different", id: 300 } },
  ]) {
    assert.throws(() => verifiedWorkflowOperator(forged, env, sha), /workflow_operator_unverified/);
  }
});

const ownerReferenceId = "886850d2-58e2-44c7-b06a-db3e89312f1a";
const attested = {
  mode: "owner_attested_lsx_permission",
  attestation: SUSPENSION_MODES.owner_attested_lsx_permission.attestation,
  date: "2026-10-16",
};
const manual = {
  mode: "manual_review_without_lsx_inactivation",
  attestation: SUSPENSION_MODES.manual_review_without_lsx_inactivation.attestation,
  date: "2026-10-16",
};
// Production shape: the provider permission is never machine-verified and the
// owner reference comes from the verified protected workflow run.
function ownerHarness() {
  const h = harness();
  h.io.readClinicPermission = async () => ({ verified: false, blockers: [] });
  h.io.verifyRelease = async () => ({ ownerReferenceId });
  h.io.now = () => new Date("2026-10-16T15:00:00Z");
  return h;
}

test("owner attestation of the LSX permission unblocks activation and is recorded", async () => {
  const h = ownerHarness();
  let journal = null;
  const save = h.io.saveRecovery;
  h.io.saveRecovery = async (record) => {
    journal ??= structuredClone(record);
    await save(record);
  };
  const receipt = await runActivation({ ...options, suspension: attested }, h.io);
  assert.equal(receipt.status, "ACTIVATED");
  assert.deepEqual(receipt.blockers, []);
  assert.equal(parseRuntime(h.current()).EVA_CLINIC_SUSPENSION_MODE, "provider_toggle");
  assert.equal(receipt.evidence.clinicPermissionVerified, false);
  assert.equal(receipt.evidence.clinicPermissionOwnerAttested, true);
  for (const record of [
    receipt.clinicSuspension,
    journal.clinicSuspension,
    h.receipts[0].clinicSuspension,
  ])
    assert.deepEqual(
      { ...record, attestationHash: undefined },
      {
        mode: "owner_attested_lsx_permission",
        runtimeMode: "provider_toggle",
        attestation: "CONFIRMO QUE A LSX HABILITOU A INATIVACAO DE PACIENTES DA MOBIMEDICAL",
        ownerReferenceId,
        attestationDate: "2026-10-16",
        source: "protected_production_workflow_dispatch",
        attestationHash: undefined,
      },
    );
  assert.match(receipt.clinicSuspension.attestationHash, /^[a-f0-9]{64}$/);
});

test("manual review path activates payments with LSX inactivation left to people", async () => {
  const h = ownerHarness();
  const receipt = await runActivation({ ...options, suspension: manual }, h.io);
  assert.equal(receipt.status, "ACTIVATED");
  assert.equal(parseRuntime(h.current()).EVA_CLINIC_SUSPENSION_MODE, "manual_review");
  assert.equal(receipt.clinicSuspension.mode, "manual_review_without_lsx_inactivation");
  assert.equal(receipt.evidence.clinicPermissionOwnerAttested, false);
});

test("without an owner choice the LSX gate still blocks, exactly as before", async () => {
  const h = ownerHarness();
  await assert.rejects(runActivation(options, h.io), /preflight_blocked/);
  await assert.rejects(
    runActivation({ ...options, suspension: { mode: "not_selected" } }, h.io),
    /preflight_blocked/,
  );
  assert.deepEqual(h.calls, []);
  assert.deepEqual(h.receipts.at(-1).blockers, ["lsx_inactivation_permission_unverified"]);
  assert.equal(h.receipts.at(-1).clinicSuspension, null);
});

test("wrong text, swapped text, stale, future or malformed dates and missing owner deny", async () => {
  const bad = [
    { ...attested, attestation: "confirmo" },
    { ...attested, attestation: manual.attestation },
    { ...manual, attestation: attested.attestation },
    { ...attested, date: "2026-09-15" },
    { ...attested, date: "2026-10-17" },
    { ...attested, date: "2026-02-30" },
    { ...attested, date: "16/10/2026" },
    { ...attested, mode: "skip_lsx" },
  ];
  for (const suspension of bad) {
    const h = ownerHarness();
    await assert.rejects(runActivation({ ...options, suspension }, h.io), /preflight_blocked/);
    assert.deepEqual(h.calls, []);
    assert.deepEqual(h.receipts.at(-1).blockers, ["lsx_owner_attestation_invalid"]);
  }
  const h = ownerHarness();
  h.io.verifyRelease = async () => ({});
  await assert.rejects(
    runActivation({ ...options, suspension: attested }, h.io),
    /preflight_blocked/,
  );
  assert.deepEqual(h.receipts.at(-1).blockers, ["lsx_owner_attestation_invalid"]);
});

test("attestation date uses the Sao Paulo calendar and accepts 30 days", () => {
  // 01:00 UTC on 17/10 is still 16/10 in Sao Paulo.
  const now = new Date("2026-10-17T01:00:00Z");
  assert.equal(clinicSuspensionDecision(attested, ownerReferenceId, now).selected, true);
  assert.equal(
    clinicSuspensionDecision({ ...attested, date: "2026-10-17" }, ownerReferenceId, now).selected,
    false,
  );
  assert.equal(
    clinicSuspensionDecision({ ...attested, date: "2026-09-16" }, ownerReferenceId, now).selected,
    true,
  );
});

test("credential blockers still apply on the attested path", async () => {
  const h = ownerHarness();
  h.io.readClinicPermission = async () => ({
    verified: false,
    blockers: ["clinic_provider_credential_missing"],
  });
  await assert.rejects(
    runActivation({ ...options, suspension: attested }, h.io),
    /preflight_blocked/,
  );
  assert.deepEqual(h.receipts.at(-1).blockers, ["clinic_provider_credential_missing"]);
});

test("workflow, stdin bridge and runner carry the three owner inputs", () => {
  const read = (file) => fs.readFileSync(new URL(`../../${file}`, import.meta.url), "utf8");
  const workflow = read(".github/workflows/activate-patient-finance.yml");
  const stdin = read("scripts/patient-finance-activation-stdin.mjs");
  for (const key of [
    "ACTIVATION_LSX_SUSPENSION_MODE",
    "ACTIVATION_LSX_OWNER_ATTESTATION",
    "ACTIVATION_LSX_ATTESTATION_DATE",
  ]) {
    assert.ok(workflow.includes(`"${key}"`), key);
    assert.ok(stdin.includes(`"${key}"`), key);
  }
  assert.ok(stdin.includes("suspension: suspensionInput(env)"));
  for (const { attestation } of Object.values(SUSPENSION_MODES))
    assert.ok(workflow.includes(`"${attestation}"`));
  assert.ok(workflow.includes("default: not_selected"));
  assert.deepEqual(
    suspensionInput({
      ACTIVATION_LSX_SUSPENSION_MODE: "m",
      ACTIVATION_LSX_OWNER_ATTESTATION: "a",
      ACTIVATION_LSX_ATTESTATION_DATE: "d",
    }),
    { mode: "m", attestation: "a", date: "d" },
  );
});

test("activation workflow validates and transfers the immutable release bundle", () => {
  const workflow = fs.readFileSync(
    new URL("../../.github/workflows/activate-patient-finance.yml", import.meta.url),
    "utf8",
  );
  const bundleSetup = workflow.slice(
    workflow.indexOf('if [[ "$ACTIVATION_MODE" == activate ]]'),
    workflow.indexOf("          node -e "),
  );

  assert.ok(bundleSetup.includes("git fetch --no-tags origin +main:refs/heads/main"));
  assert.ok(bundleSetup.includes('test "$(git rev-parse refs/heads/main)" = "$RELEASE_SHA"'));
  assert.ok(bundleSetup.includes('test "$(git rev-parse HEAD)" = "$RELEASE_SHA"'));
  assert.ok(bundleSetup.includes('git bundle create "$bundle" refs/heads/main'));
  assert.ok(bundleSetup.includes('git bundle list-heads "$bundle"'));
  assert.ok(bundleSetup.includes("mktemp -d /opt/evadisparador/releases/.bundle-XXXXXXXXXX"));
  assert.ok(bundleSetup.includes('"$bundle" "ederson.junior@$VPS_HOST:$bundle_dir/source.bundle"'));
  assert.ok(bundleSetup.includes('bundle_env="EVA_RELEASE_BUNDLE=$bundle_dir/source.bundle "'));
  assert.ok(workflow.includes("trap cleanup_bundle EXIT"));
  assert.ok(workflow.includes("rm -f -- '$bundle_dir/source.bundle'"));
  assert.ok(workflow.includes("Warning: temporary release bundle cleanup needs reconciliation."));
});
