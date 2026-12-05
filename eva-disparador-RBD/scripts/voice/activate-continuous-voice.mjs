import { execFileSync } from "node:child_process";
import { createHash } from "node:crypto";
import { mkdirSync, writeFileSync } from "node:fs";
import { dirname, resolve } from "node:path";
import { fileURLToPath } from "node:url";

export const projectRef = "cuzhggjtfamlhdvbzafj";
export const empresaId = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
// Public operation label, not authentication material. Keep stable across retries.
export const activationOperationId = "eva-voice-economy-20260906-v1";
export const deviceIds = [
  "0c500500-1ed1-40c9-9e60-093c338a6ef8",
  "6460e07c-7e34-4f94-b036-cb7d14b0345d",
  "52530a40-f714-4f93-92ee-de855d4fc8cd",
  "8f8e0813-b03b-4c88-adff-2151ccc898ab",
];
export function activationRequest(actorId) {
  return {
    p_actor_user_id: actorId,
    p_empresa_id: empresaId,
    p_agent_id: "6bffe308-48d7-45d6-84ab-883035fe3231",
    p_device_ids: deviceIds,
    p_expires_at: "2027-08-29T23:39:20.425096Z",
    p_idempotency_key: activationOperationId,
    p_reason:
      "C-Level autorizou voz receptiva econômica em toda EVA elegível, IA2 nos chips, sem campanhas ou recarga extra.",
  };
}
export function historyResetRequest(actorId, env) {
  const conversations = Number(env.RESET_EXPECTED_CONVERSATIONS);
  const messages = Number(env.RESET_EXPECTED_MESSAGES);
  if (
    env.RESET_CONFIRMATION !== "ARCHIVE_MOBIMEDICAL_HISTORY_RECOVERABLY" ||
    !Number.isInteger(conversations) ||
    conversations < 1 ||
    conversations > 10000 ||
    !Number.isInteger(messages) ||
    messages < 0 ||
    messages > 1000000 ||
    !/^\d+$/.test(env.RESET_EXPECTED_CONVERSATIONS ?? "") ||
    !/^\d+$/.test(env.RESET_EXPECTED_MESSAGES ?? "")
  )
    throw new Error("HISTORY_RESET_EXACT_SNAPSHOT_REQUIRED");
  return {
    p_actor_user_id: actorId,
    p_empresa_id: empresaId,
    p_expected_conversations: conversations,
    p_expected_messages: messages,
    p_idempotency_key: "eva-history-reset-20260906-v1",
    p_reason:
      "C-Level autorizou arquivamento recuperável do histórico MobiMedical, preservando clientes e financeiro; campanhas pausadas.",
  };
}
export function assertReady(sha, headers, body) {
  if (
    !/^[a-f0-9]{40}$/.test(sha ?? "") ||
    headers.get("x-eva-release") !== sha ||
    body.status !== "ok" ||
    body.checks?.config?.status !== "ok" ||
    body.checks?.supabase?.status !== "ok"
  ) {
    throw new Error("VOICE_ACTIVATION_RELEASE_NOT_READY");
  }
}
export function assertOperatorGate(env) {
  if (
    env.GITHUB_REF !== "refs/heads/main" ||
    env.ACTIVATION_CONFIRMATION !== "ENABLE_EVA_CONTINUOUS_VOICE" ||
    env.BUDGET_CONFIRMATION !== "EXISTING_CREDITS_AUTO_RECHARGE_OFF" ||
    env.EVA_SCHEDULER_MODE_VERIFIED !== "true"
  ) {
    throw new Error("VOICE_ACTIVATION_OPERATOR_GATE_REQUIRED");
  }
}
export function campaignFingerprint(rows) {
  if (!Array.isArray(rows) || rows.some((row) => row.status === "running")) {
    throw new Error("VOICE_ACTIVATION_CAMPAIGNS_MUST_NOT_BE_RUNNING");
  }
  return createHash("sha256")
    .update(JSON.stringify([...rows].sort((a, b) => a.id.localeCompare(b.id))))
    .digest("hex");
}

async function main() {
  assertOperatorGate(process.env);
  historyResetRequest("preflight", process.env);
  const artifact = resolve(
    process.env.VOICE_RECEIPT_PATH ?? ".artifacts/voice-economy/activation.json",
  );
  mkdirSync(dirname(artifact), { recursive: true });
  const saveReceipt = (value) => writeFileSync(artifact, JSON.stringify(value, null, 2) + "\n");
  const sha = process.env.GITHUB_SHA;
  const ready = await fetch("https://crm.yattatecnologia.com/readyz", {
    signal: AbortSignal.timeout(20_000),
  });
  if (!ready.ok) throw new Error(`VOICE_READY_HTTP_${ready.status}`);
  assertReady(sha, ready.headers, await ready.json());

  // The existing central service credential stays in runner memory only.
  // No credentials are accepted as user input or emitted in receipts.
  let keys;
  try {
    keys = JSON.parse(
      execFileSync(
        "supabase",
        ["projects", "api-keys", "--project-ref", projectRef, "--output", "json"],
        { encoding: "utf8", stdio: ["ignore", "pipe", "pipe"] },
      ),
    );
  } catch {
    throw new Error("VOICE_ACTIVATION_CENTRAL_SERVICE_KEY_UNAVAILABLE");
  }
  const key = keys.find((item) => item.name === "service_role")?.api_key;
  if (typeof key !== "string" || key.length < 32) {
    throw new Error("VOICE_ACTIVATION_CENTRAL_SERVICE_KEY_UNAVAILABLE");
  }
  console.log(`::add-mask::${key}`);
  const base = `https://${projectRef}.supabase.co/rest/v1/`;
  async function request(stage, path, payload) {
    const response = await fetch(base + path, {
      method: payload === undefined ? "GET" : "POST",
      headers: {
        Authorization: `Bearer ${key}`,
        apikey: key,
        "Content-Type": "application/json",
      },
      body: payload === undefined ? undefined : JSON.stringify(payload),
      signal: AbortSignal.timeout(30_000),
    });
    if (!response.ok) {
      // Never print provider bodies: they may contain sensitive data.
      throw new Error(`VOICE_${stage}_HTTP_${response.status}`);
    }
    return response.json();
  }
  const actors = await request(
    "ACTOR",
    "profiles?select=id&email=eq.yattatecnologia%40gmail.com&active=eq.true",
  );
  if (actors.length !== 1) throw new Error("VOICE_ACTIVATION_ACTOR_AMBIGUOUS");
  const campaignPath = `blast_campaigns?select=id,status&empresa_id=eq.${empresaId}&order=id&limit=10000`;
  const beforeCampaigns = await request("CAMPAIGNS_BEFORE", campaignPath);
  if (beforeCampaigns.length >= 10000) throw new Error("VOICE_CAMPAIGN_SNAPSHOT_TRUNCATED");
  const beforeHash = campaignFingerprint(beforeCampaigns);
  const historyReset = await request(
    "HISTORY_RESET",
    "rpc/eva_conversation_history_reset_for_actor",
    historyResetRequest(actors[0].id, process.env),
  );
  saveReceipt({
    stage: "HISTORY_RESET_RECORDED",
    releaseSha: sha,
    historyReset,
    voiceActivationVerified: false,
  });
  if (historyReset.status !== "EXECUTED" || historyReset.recoverable !== true) {
    throw new Error("HISTORY_RESET_INVALID_RECEIPT");
  }
  const receipt = await request(
    "ACTIVATE",
    "rpc/eva_voice_continuous_activate_for_actor",
    activationRequest(actors[0].id),
  );
  if (receipt.status !== "EXECUTED" || receipt.scopes?.length !== 4) {
    throw new Error("VOICE_ACTIVATION_INVALID_RECEIPT");
  }
  for (const deviceId of deviceIds) {
    const policy = await request("RESOLVE", "rpc/eva_voice_reply_resolve", {
      p_empresa_id: empresaId,
      p_device_id: deviceId,
    });
    if (
      policy.enabled !== true ||
      policy.mode !== "mirror_inbound" ||
      policy.modelId !== "eleven_flash_v2_5" ||
      policy.maxTextChars !== 600
    ) {
      throw new Error("VOICE_ACTIVATION_POLICY_RECONCILIATION_FAILED");
    }
  }
  const afterHash = campaignFingerprint(await request("CAMPAIGNS_AFTER", campaignPath));
  if (beforeHash !== afterHash) throw new Error("VOICE_ACTIVATION_CAMPAIGNS_CHANGED");
  const result = {
    ...receipt,
    historyReset,
    releaseSha: sha,
    verifiedAt: new Date().toISOString(),
    campaignFingerprint: afterHash,
    budgetPolicy: "existing_credits_only_auto_recharge_off",
    newAudioDeliveryVerified: false,
  };
  saveReceipt(result);
  console.log(JSON.stringify({ status: "ACTIVATED", commandId: receipt.commandId, devices: 4 }));
}

if (process.argv[1] && resolve(process.argv[1]) === fileURLToPath(import.meta.url)) {
  main().catch((error) => {
    console.error(error instanceof Error ? error.message : "VOICE_ACTIVATION_FAILED");
    process.exitCode = 1;
  });
}
