import fs from "node:fs";
import path from "node:path";
import os from "node:os";
import { execFileSync } from "node:child_process";
import { pathToFileURL } from "node:url";
import { randomBytes } from "node:crypto";
import { disabledScopes, verifyRuntimeRecreate } from "./production-runtime-recreate.mjs";
import {
  SCOPE,
  PROJECT,
  fail,
  fingerprint,
  parseRuntime,
  patchRuntime,
  runActivation,
} from "./lib/patient-finance-activation.mjs";

const ROOT = "/opt/evadisparador";
const RUNTIME = `${ROOT}/production/runtime.env`;
const SCHEDULER = `${ROOT}/production/scheduler.env`;
export const REPO = "YattaTecnologiaTI/eva-disparador";
export const PRODUCTION_PATHS = Object.freeze({
  runtime: RUNTIME,
  scheduler: SCHEDULER,
  activeRelease: `${ROOT}/production/releases/active-release`,
  activeWeb: `${ROOT}/production/releases/active-container`,
  activeScheduler: `${ROOT}/production/releases/active-scheduler`,
});

export function verifiedWorkflowOperator(run, env, sha) {
  if (
    String(run?.id) !== env.GITHUB_RUN_ID ||
    run.run_attempt !== Number(env.GITHUB_RUN_ATTEMPT) ||
    run.repository?.full_name !== REPO ||
    run.head_sha !== sha ||
    run.head_branch !== "main" ||
    run.event !== "workflow_dispatch" ||
    run.path !== ".github/workflows/activate-patient-finance.yml" ||
    run.status !== "in_progress" ||
    run.actor?.login !== env.GITHUB_ACTOR ||
    String(run.actor?.id) !== env.GITHUB_ACTOR_ID ||
    !run.triggering_actor?.login ||
    run.triggering_actor.login !== env.GITHUB_TRIGGERING_ACTOR
  )
    fail("workflow_operator_unverified");
  return {
    authority: "protected_production_workflow_dispatch",
    repository: REPO,
    runId: String(run.id),
    runAttempt: run.run_attempt,
    actor: { login: run.actor.login, id: String(run.actor.id) },
    triggeringActor: { login: run.triggering_actor.login, id: String(run.triggering_actor.id) },
    ownerReferenceId: env.ACTIVATION_OWNER_REFERENCE_ID,
    ownerReferenceIsOperatorAuthentication: false,
  };
}
const READY = "https://crm.yattatecnologia.com/readyz";

export function suspensionInput(env) {
  return {
    mode: env.ACTIVATION_LSX_SUSPENSION_MODE,
    attestation: env.ACTIVATION_LSX_OWNER_ATTESTATION,
    date: env.ACTIVATION_LSX_ATTESTATION_DATE,
  };
}

export function scopedEdgeDeploymentProof(before, after) {
  if (!Array.isArray(before) || !Array.isArray(after)) return null;
  const previous = before.filter((item) => item.slug === "asaas-payment-inbox-worker");
  const current = after.filter((item) => item.slug === "asaas-payment-inbox-worker");
  if (previous.length > 1 || current.length !== 1) return null;
  const deployed = current[0];
  const hashPattern = /^[a-f0-9]{64}$/;
  // The Supabase CLI does not republish a function whose bundle is unchanged
  // ("No change found"), so the version stays the same. That deploy still
  // proves the live worker is this release's code when the bundle hash is
  // identical before and after the run.
  const unchangedBundle =
    previous.length === 1 &&
    previous[0].id === deployed.id &&
    previous[0].version === deployed.version &&
    hashPattern.test(deployed.ezbr_sha256 ?? "") &&
    previous[0].ezbr_sha256 === deployed.ezbr_sha256 &&
    previous[0].updated_at === deployed.updated_at;
  if (
    typeof deployed.id !== "string" ||
    !deployed.id ||
    deployed.status !== "ACTIVE" ||
    !Number.isInteger(deployed.version) ||
    (deployed.version <= (previous[0]?.version ?? 0) && !unchangedBundle)
  )
    return null;
  const proof = { id: deployed.id, version: deployed.version };
  // ezbr_sha256 is the deployed bundle hash. Setting any Supabase secret bumps
  // `version` on every function without changing the code or updated_at
  // (observed 19/10: all 132 functions +1, same hash), so the code identity,
  // not the version number, proves the worker is still the deployed release.
  if (/^[a-f0-9]{64}$/.test(deployed.ezbr_sha256 ?? "") && Number.isInteger(deployed.updated_at))
    Object.assign(proof, { codeHash: deployed.ezbr_sha256, updatedAt: deployed.updated_at });
  return proof;
}

/** The live worker is still the code the deploy artifact proved. A later
 * version is accepted only with the same id, bundle hash and updated_at. */
export function edgeDeploymentStillCurrent(functions, proof) {
  if (!Array.isArray(functions) || !proof) return false;
  const live = functions.filter((item) => item?.slug === "asaas-payment-inbox-worker");
  if (live.length !== 1) return false;
  const [current] = live;
  if (current.status !== "ACTIVE" || current.id !== proof.id) return false;
  if (!proof.codeHash) return current.version === proof.version;
  return (
    Number.isInteger(current.version) &&
    current.version >= proof.version &&
    current.ezbr_sha256 === proof.codeHash &&
    current.updated_at === proof.updatedAt
  );
}

/** Stable, credential-free failure code naming the program and exit status,
 * e.g. patient_finance_local_command_failed_bash_exit_128 (deploy script). */
export function localCommandFailure(file, error) {
  const program =
    path
      .basename(String(file))
      .replace(/[^a-z0-9]/gi, "")
      .toLowerCase() || "unknown";
  const status = Number.isInteger(error?.status) ? `exit_${error.status}` : "not_started";
  return `local_command_failed_${program}_${status}`;
}

function command(file, args, env = process.env) {
  try {
    return execFileSync(file, args, {
      env,
      encoding: "utf8",
      stdio: ["ignore", "pipe", "pipe"],
      maxBuffer: 4_194_304,
    }).trim();
  } catch (error) {
    return fail(localCommandFailure(file, error));
  }
}
function protectedRead(file) {
  const stat = fs.lstatSync(file);
  if (!stat.isFile() || stat.isSymbolicLink() || stat.mode & 0o077)
    fail("file_permissions_invalid");
  return fs.readFileSync(file, "utf8");
}
function atomicSave(file, content) {
  const temporary = `${file}.${randomBytes(12).toString("hex")}.tmp`;
  const fd = fs.openSync(temporary, "wx", 0o600);
  try {
    fs.writeFileSync(fd, content);
    fs.fsyncSync(fd);
  } finally {
    fs.closeSync(fd);
  }
  fs.renameSync(temporary, file);
}
async function request(url, headers, method = "GET", body) {
  let response;
  try {
    response = await fetch(url, {
      method,
      headers,
      redirect: "error",
      signal: AbortSignal.timeout(30_000),
      ...(body === undefined ? {} : { body: JSON.stringify(body) }),
    });
  } catch {
    return fail("upstream_unavailable");
  }
  if (!response.ok) fail(`upstream_http_${response.status}`);
  return readBoundedJson(response);
}

export async function readBoundedJson(response, limit = 4_194_304) {
  if (!response.body) return null;
  const reader = response.body.getReader();
  const chunks = [];
  let size = 0;
  try {
    while (true) {
      const { value, done } = await reader.read();
      if (done) break;
      size += value.byteLength;
      if (size > limit) {
        await reader.cancel();
        fail("upstream_oversized");
      }
      chunks.push(value);
    }
  } finally {
    reader.releaseLock();
  }
  let content;
  try {
    content = new TextDecoder("utf-8", { fatal: true }).decode(Buffer.concat(chunks));
    return content ? JSON.parse(content) : null;
  } catch {
    return fail("upstream_invalid");
  }
}

/** Direct evidence from the same authenticated Asaas credential used by EVA.
 * No charge/customer/subscription or webhook mutation endpoint is supported. */
export async function verifyAsaasReadOnly(runtime, database, rpc, get = request) {
  let connections;
  try {
    connections = JSON.parse(runtime.EVA_ASAAS_WEBHOOK_CONNECTIONS ?? "null");
  } catch {
    fail("connection_invalid");
  }
  if (!Array.isArray(connections)) return { blockers: ["asaas_connection_mapping_missing"] };
  const selected = connections.filter(
    (entry) => entry.empresaId === SCOPE.empresaId && entry.environment === "production",
  );
  if (selected.length !== 1 || !selected[0].accountRef || !selected[0].token)
    return { blockers: ["asaas_connection_mapping_missing"] };
  const credential = await rpc("eva_finance_asaas_runtime_secret", {});
  if (typeof credential !== "string" || credential.length < 20) fail("asaas_credential_missing");
  const headers = {
    access_token: credential,
    accept: "application/json",
    "User-Agent": "EVA-Finance-Activation/1.0",
  };
  const account = await get("https://api.asaas.com/v3/myAccount", headers);
  const commercial = await get("https://api.asaas.com/v3/myAccount/commercialInfo/", headers);
  const hooks = await get("https://api.asaas.com/v3/webhooks?limit=100&offset=0", headers);
  const blockers = [];
  const accountRefs = await asaasAccountReferences(account, headers, get);
  if (!accountRefs.includes(selected[0].accountRef))
    blockers.push("asaas_provider_account_reference_unverified");
  const cnpj = String(commercial?.cpfCnpj ?? "").replace(/\D/g, "");
  if (
    !/^\d{14}$/.test(cnpj) ||
    cnpj !== database.cnpj ||
    !/^[a-f0-9]{64}$/.test(database.legalIdentityHash ?? "")
  )
    blockers.push("asaas_legal_identity_mismatch");
  const matching = hooks?.data?.filter(
    (hook) => hook.url === `https://${PROJECT}.supabase.co/functions/v1/asaas-webhook`,
  );
  if (
    hooks?.hasMore !== false ||
    !Array.isArray(matching) ||
    matching.length !== 1 ||
    !matching[0].id ||
    matching[0].enabled !== true ||
    matching[0].interrupted !== false ||
    // Asaas hides authToken on GET today (null). A returned token must match;
    // a hidden one is recorded as such and is fail-closed at asaas-webhook,
    // which rejects any event whose token is not in the runtime mapping.
    (matching[0].authToken != null && matching[0].authToken !== selected[0].token) ||
    !["PAYMENT_RECEIVED", "PAYMENT_OVERDUE", "PAYMENT_REFUNDED", "PAYMENT_DELETED"].every((event) =>
      matching[0].events?.includes(event),
    )
  )
    blockers.push("asaas_webhook_configuration_unverified");
  const webhookTokenProof =
    typeof matching?.[0]?.authToken === "string" ? "provider_read_match" : "provider_hides_token";
  return {
    blockers,
    accountRef: selected[0].accountRef,
    webhookTokenHash: fingerprint(selected[0].token),
    webhookTokenProof,
    evidenceHash: fingerprint({
      accountRefs,
      cnpj,
      webhookId: matching?.[0]?.id,
      events: matching?.[0]?.events,
      webhookTokenProof,
    }),
  };
}

/** Identifiers of the authenticated Asaas account. /v3/myAccount returns
 * id=null today, so the walletId (/v3/wallets, exactly one) and the account
 * number "conta-dígito" (/v3/myAccount/accountNumber) are also accepted. Both
 * are read-only GETs; a failed optional read only removes that candidate. */
export async function asaasAccountReferences(account, headers, get = request) {
  const refs = [];
  if (typeof account?.id === "string" && account.id) refs.push(account.id);
  const optional = async (url) => {
    try {
      return await get(url, headers);
    } catch {
      return null;
    }
  };
  const wallets = await optional("https://api.asaas.com/v3/wallets?limit=10&offset=0");
  const walletIds = Array.isArray(wallets?.data)
    ? wallets.data.map((wallet) => wallet?.id).filter((id) => typeof id === "string" && id)
    : [];
  if (walletIds.length === 1 && wallets.hasMore !== true) refs.push(walletIds[0]);
  const number = await optional("https://api.asaas.com/v3/myAccount/accountNumber");
  const digits = (value) => String(value ?? "").replace(/\D/g, "");
  if (digits(number?.account) && digits(number?.accountDigit).length === 1)
    refs.push(`${digits(number.account)}-${digits(number.accountDigit)}`);
  return [...new Set(refs)];
}

export function productionAdapters(env) {
  if (!env.GH_TOKEN || !env.SUPABASE_ACCESS_TOKEN) fail("operator_credentials_required");
  if (
    !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/.test(env.ACTIVATION_OWNER_REFERENCE_ID ?? "")
  )
    fail("actor_required");
  const initialRuntime = protectedRead(RUNTIME);
  let schedulerText = protectedRead(SCHEDULER);
  const values = parseRuntime(initialRuntime);
  if (!values.SUPABASE_SERVICE_ROLE_KEY) fail("service_credential_missing");
  const apiHeaders = {
    authorization: `Bearer ${env.SUPABASE_ACCESS_TOKEN}`,
    "content-type": "application/json",
  };
  const rpcHeaders = {
    authorization: `Bearer ${values.SUPABASE_SERVICE_ROLE_KEY}`,
    apikey: values.SUPABASE_SERVICE_ROLE_KEY,
    "content-type": "application/json",
  };
  const rpc = (name, body) =>
    request(`https://${PROJECT}.supabase.co/rest/v1/rpc/${name}`, rpcHeaders, "POST", body);
  const management = `https://api.supabase.com/v1/projects/${PROJECT}`;
  const github = (route) =>
    request(`https://api.github.com/repos/${REPO}/${route}`, {
      authorization: `Bearer ${env.GH_TOKEN}`,
      accept: "application/vnd.github+json",
      "X-GitHub-Api-Version": "2022-11-28",
    });
  let releaseSha;
  let receiptDirectory;
  let edgeProof;
  const inspect = (name) => JSON.parse(command("docker", ["inspect", name]))[0];
  const active = (kind) => protectedRead(`${ROOT}/production/releases/active-${kind}`).trim();
  async function secretInventory() {
    const items = await request(`${management}/secrets`, apiHeaders);
    if (
      !Array.isArray(items) ||
      items.some((item) => !item.name || !/^[a-f0-9]{64}$/i.test(item.value ?? ""))
    )
      fail("secret_inventory_invalid");
    return Object.fromEntries(
      items
        .map((item) => [item.name, item.value.toLowerCase()])
        .sort(([a], [b]) => a.localeCompare(b)),
    );
  }
  return {
    verifyRelease: async (sha) => {
      releaseSha = sha;
      const operator = verifiedWorkflowOperator(
        await github(`actions/runs/${env.GITHUB_RUN_ID}`),
        env,
        sha,
      );
      const main = await github("git/ref/heads/main");
      // O filtro head_sha da API do GitHub pode voltar vazio (visto em 22/10/2026);
      // busca as execuções recentes do main e filtra pelo SHA aqui.
      const ci = await github(`actions/workflows/ci.yml/runs?branch=main&event=push&per_page=100`);
      const latest = ci.workflow_runs
        ?.filter((run) => run.head_sha === sha)
        .sort((a, b) => b.id - a.id)[0];
      if (
        main.object?.sha !== sha ||
        latest?.head_sha !== sha ||
        latest.status !== "completed" ||
        latest.conclusion !== "success" ||
        latest.head_branch !== "main"
      )
        fail("main_certification_required");
      if (!edgeProof) {
        const runs = await github(
          `actions/workflows/deploy-production.yml/runs?branch=main&event=workflow_dispatch&per_page=100`,
        );
        const candidates =
          runs.workflow_runs
            ?.filter(
              (run) =>
                run.head_sha === sha && run.status === "completed" && run.conclusion === "success",
            )
            .sort((a, b) => b.id - a.id) ?? [];
        for (const run of candidates) {
          const artifacts = await github(`actions/runs/${run.id}/artifacts?per_page=100`);
          const name = `edge-function-inventory-${sha}`;
          if (!artifacts.artifacts?.some((artifact) => artifact.name === name && !artifact.expired))
            continue;
          const directory = fs.mkdtempSync(path.join(os.tmpdir(), "eva-finance-proof-"));
          try {
            command(
              "gh",
              [
                "run",
                "download",
                String(run.id),
                "--repo",
                REPO,
                "--name",
                name,
                "--dir",
                directory,
              ],
              { ...process.env, GH_TOKEN: env.GH_TOKEN },
            );
            const before = JSON.parse(
              fs.readFileSync(path.join(directory, "functions-before.json"), "utf8"),
            );
            const after = JSON.parse(
              fs.readFileSync(path.join(directory, "functions-after.json"), "utf8"),
            );
            edgeProof = scopedEdgeDeploymentProof(before, after);
            if (edgeProof) break;
          } finally {
            // Only the unique directory created above is removed; artifacts
            // contain version metadata, never credentials or provider payloads.
            fs.rmSync(directory, { recursive: true });
          }
        }
        if (!edgeProof) fail("scoped_edge_deployment_receipt_required");
      }
      const functions = await request(`${management}/functions`, apiHeaders);
      if (!edgeDeploymentStillCurrent(functions, edgeProof)) fail("scoped_edge_deployment_drift");
      const authority = await request(
        `${management}/database/query/read-only`,
        apiHeaders,
        "POST",
        {
          query: `select private.eva_profile_is_active('${env.ACTIVATION_OWNER_REFERENCE_ID}'::uuid) and private.eva_is_c_level_owner('${env.ACTIVATION_OWNER_REFERENCE_ID}'::uuid) and private.eva_has_capability('${SCOPE.empresaId}'::uuid,'finance.management.manage','${env.ACTIVATION_OWNER_REFERENCE_ID}'::uuid) as allowed`,
          read_only: true,
        },
      );
      if (!Array.isArray(authority) || authority.length !== 1 || authority[0].allowed !== true)
        fail("actor_clevel_required");
      if (
        command("git", ["rev-parse", "HEAD"]) !== sha ||
        command("git", ["status", "--porcelain", "--untracked-files=no"])
      )
        fail("immutable_checkout_required");
      command("git", [
        "ls-files",
        "--error-unmatch",
        "scripts/patient-finance-activation.mjs",
        "scripts/patient-finance-activation-stdin.mjs",
        "scripts/lib/patient-finance-activation.mjs",
        "scripts/production-runtime-recreate.mjs",
        "scripts/deploy-production-vps.sh",
        ".github/workflows/activate-patient-finance.yml",
      ]);
      const ready = await fetch(READY, { redirect: "error", signal: AbortSignal.timeout(30_000) });
      const body = await readBoundedJson(ready);
      if (
        !ready.ok ||
        ready.headers.get("x-eva-release") !== sha ||
        body.status !== "ok" ||
        body.checks?.config?.status !== "ok" ||
        body.checks?.supabase?.status !== "ok" ||
        active("release") !== sha
      )
        fail("deployed_release_mismatch");
      for (const [state, role] of [
        ["container", "web"],
        ["scheduler", "scheduler"],
      ]) {
        const container = inspect(active(state));
        if (
          container.Config?.Labels?.["com.yatta.eva.release"] !== sha ||
          container.Config?.Labels?.["com.yatta.eva.role"] !== role ||
          container.State?.Health?.Status !== "healthy"
        )
          fail("container_release_mismatch");
      }
      return operator;
    },
    readRuntime: async () => protectedRead(RUNTIME),
    readDatabase: async () => {
      const runtime = parseRuntime(protectedRead(RUNTIME));
      let configured;
      try {
        configured = JSON.parse(runtime.EVA_ASAAS_WEBHOOK_CONNECTIONS ?? "[]").filter(
          (entry) => entry.empresaId === SCOPE.empresaId && entry.environment === "production",
        );
      } catch {
        fail("connection_invalid");
      }
      if (configured.length !== 1 || typeof configured[0].accountRef !== "string")
        return { databaseReady: false, blockers: ["asaas_connection_mapping_missing"] };
      return rpc("eva_mobimedical_finance_activation_preflight", {
        p_empresa_id: SCOPE.empresaId,
        p_product_id: SCOPE.productId,
        p_account_ref: configured[0].accountRef,
      });
    },
    readProvider: (runtime, database) => verifyAsaasReadOnly(runtime, database, rpc),
    // The documented POST toggle-patient-status returns 403 if the system
    // setting is off. Calling it as a probe would mutate a real patient. The
    // provider exposes no documented read-only permission endpoint, so this
    // adapter never reports the permission as machine-verified. The owner's
    // explicit choice (attestation or manual review) comes from the protected
    // workflow inputs and is validated by runActivation.
    readClinicPermission: async (database) => {
      const inventory = await secretInventory();
      const runtime = parseRuntime(protectedRead(RUNTIME));
      const blockers = [];
      if (!inventory.MEDICAL_API_TOKEN) blockers.push("clinic_provider_credential_missing");
      if (
        runtime.MEDICAL_API_TOKEN &&
        inventory.MEDICAL_API_TOKEN !== fingerprint(runtime.MEDICAL_API_TOKEN)
      )
        blockers.push("clinic_provider_credential_drift");
      if (
        ![
          "https://portal.mobimedical.com.br",
          "https://mobimedicaltelemedicina.lsxmedical.com",
        ].includes(database.clinicProviderBaseUrl?.replace(/\/$/, ""))
      )
        blockers.push("clinic_provider_origin_invalid");
      return {
        verified: false,
        blockers,
        credentialPresent: Boolean(inventory.MEDICAL_API_TOKEN),
        blocker: "lsx_inactivation_permission_unverified",
        setting: "Permitir que a clínica inative pacientes",
        source: "https://portal.mobimedical.com.br/painel/api/",
      };
    },
    secretInventory,
    readRecovery: async () => {
      const file = `${ROOT}/production/releases/finance-activation-${releaseSha}.journal.json`;
      return fs.existsSync(file) ? JSON.parse(protectedRead(file)) : null;
    },
    saveRecovery: async (record) =>
      atomicSave(
        `${ROOT}/production/releases/finance-activation-${releaseSha}.journal.json`,
        JSON.stringify(record),
      ),
    clearRecovery: async () =>
      atomicSave(
        `${ROOT}/production/releases/finance-activation-${releaseSha}.journal.json`,
        JSON.stringify({ releaseSha, completed: true }),
      ),
    compareAndSwapRuntime: async (expected, next, updates, recovery) => {
      const current = protectedRead(RUNTIME);
      if (fingerprint(current) !== expected || protectedRead(SCHEDULER) !== schedulerText)
        fail("runtime_cas_failed");
      const before = parseRuntime(current);
      // Both files are recoverable before any Edge write. No unrelated setting
      // is reconstructed from a container or silently removed.
      for (const file of [RUNTIME, SCHEDULER]) {
        const backup = `${file}.finance-${releaseSha}.backup`;
        if (!fs.existsSync(backup))
          fs.writeFileSync(backup, protectedRead(file), { mode: 0o600, flag: "wx" });
      }
      const schedulerValues = Object.fromEntries(
        schedulerText
          .split(/\r?\n/)
          .filter((line) => /^[A-Z][A-Z0-9_]*=/.test(line))
          .map((line) => [line.slice(0, line.indexOf("=")), line.slice(line.indexOf("=") + 1)]),
      );
      for (const key of Object.keys(updates))
        if (
          schedulerValues[key] !== undefined &&
          schedulerValues[key] !== before[key] &&
          (!recovery || recovery.previousHostDigests?.[key] !== fingerprint(schedulerValues[key]))
        )
          fail("scheduler_configuration_drift");
      const schedulerWithProject = schedulerValues.SUPABASE_URL
        ? schedulerText
        : `${schedulerText}\nSUPABASE_URL=https://${PROJECT}.supabase.co\n`;
      schedulerText = patchRuntime(schedulerWithProject, updates);
      // Runtime goes first so generated material is always recoverable if the
      // process exits between the two atomic file replacements.
      atomicSave(RUNTIME, next);
      atomicSave(SCHEDULER, schedulerText);
    },
    setSecrets: async (updates, expected) => {
      // Supabase has no conditional-secret-write API. The shared production
      // workflow lock serializes managed writers; this full inventory recheck
      // detects drift, but is not a cross-system atomic CAS.
      if (fingerprint(await secretInventory()) !== fingerprint(expected))
        fail("secret_inventory_drift");
      await request(
        `${management}/secrets`,
        apiHeaders,
        "POST",
        Object.entries(updates).map(([name, value]) => ({ name, value })),
      );
    },
    reloadRuntime: async (sha, phase) => {
      const generation = `r${env.GITHUB_RUN_ID}-${Number(env.GITHUB_RUN_ATTEMPT) * 10 + (phase === "consumers" ? 1 : 2)}`;
      const packet = {
        releaseSha: sha,
        generation,
        confirmation: "RECREATE_EVA_RUNTIME_SAME_SHA",
        // Existing runtime packet calls this owner-attestation field actorUserId.
        // It grants no DB permission. The actual operator is independently
        // identified from this protected workflow's live GitHub run above.
        actorUserId: env.ACTIVATION_OWNER_REFERENCE_ID,
        authorizationReference: `github:${REPO}/actions/runs/${env.GITHUB_RUN_ID}`,
        reason: env.ACTIVATION_REASON,
        scope: {
          deploy_application: true,
          edge_manifest: "pr156_full",
          ...Object.fromEntries(disabledScopes.map((name) => [name, false])),
        },
      };
      const encoded = Buffer.from(JSON.stringify(packet)).toString("base64");
      verifyRuntimeRecreate(encoded, sha, generation);
      command("bash", [path.resolve("scripts/deploy-production-vps.sh"), sha], {
        ...process.env,
        EVA_REPO_DIR: `${ROOT}/release-source`,
        EVA_RUNTIME_RECREATE: "true",
        EVA_RUNTIME_GENERATION: generation,
        EVA_RUNTIME_RECREATE_PACKET: encoded,
      });
    },
    verifyRuntime: async (sha, updates) => {
      for (const state of ["container", "scheduler"]) {
        const container = inspect(active(state));
        const environment = Object.fromEntries(
          container.Config.Env.map((line) => [
            line.slice(0, line.indexOf("=")),
            line.slice(line.indexOf("=") + 1),
          ]),
        );
        if (
          container.Config.Labels["com.yatta.eva.release"] !== sha ||
          Object.entries(updates).some(([key, value]) => environment[key] !== value)
        )
          fail("runtime_readback_failed");
      }
    },
    receipt: async (receipt) => {
      if (!receiptDirectory) {
        receiptDirectory = `${ROOT}/production/releases/finance-activation-${releaseSha}`;
        fs.mkdirSync(receiptDirectory, { mode: 0o700, recursive: true });
        const stat = fs.lstatSync(receiptDirectory);
        if (!stat.isDirectory() || stat.isSymbolicLink() || stat.mode & 0o077)
          fail("receipt_directory_invalid");
      }
      const number = fs.readdirSync(receiptDirectory).length;
      fs.writeFileSync(
        `${receiptDirectory}/${String(number).padStart(4, "0")}.json`,
        JSON.stringify(receipt) + "\n",
        { flag: "wx", mode: 0o600 },
      );
    },
  };
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  try {
    const result = await runActivation(
      {
        mode: process.env.ACTIVATION_MODE ?? "preflight",
        sha: process.env.RELEASE_SHA,
        confirmation: process.env.ACTIVATION_CONFIRMATION,
        reason: process.env.ACTIVATION_REASON,
        suspension: suspensionInput(process.env),
      },
      productionAdapters(process.env),
    );
    console.log(JSON.stringify(result));
  } catch (error) {
    console.error(
      /^patient_finance_[a-z0-9_]+$/.test(error?.message ?? "")
        ? error.message
        : "patient_finance_activation_failed",
    );
    process.exitCode = 1;
  }
}
