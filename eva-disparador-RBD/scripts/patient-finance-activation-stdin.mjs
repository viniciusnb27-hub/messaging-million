import { productionAdapters, suspensionInput } from "./patient-finance-activation.mjs";
import { runActivation } from "./lib/patient-finance-activation.mjs";

// Credentials travel over authenticated SSH stdin and remain in memory only.
try {
  const chunks = [];
  let size = 0;
  for await (const chunk of process.stdin) {
    size += chunk.length;
    if (size > 65_536) throw new Error("patient_finance_input_oversized");
    chunks.push(chunk);
  }
  const env = JSON.parse(Buffer.concat(chunks).toString("utf8"));
  const allowed = new Set([
    "RELEASE_SHA",
    "ACTIVATION_MODE",
    "ACTIVATION_CONFIRMATION",
    "ACTIVATION_OWNER_REFERENCE_ID",
    "ACTIVATION_REASON",
    "ACTIVATION_LSX_SUSPENSION_MODE",
    "ACTIVATION_LSX_OWNER_ATTESTATION",
    "ACTIVATION_LSX_ATTESTATION_DATE",
    "GH_TOKEN",
    "SUPABASE_ACCESS_TOKEN",
    "GITHUB_RUN_ID",
    "GITHUB_RUN_ATTEMPT",
    "GITHUB_ACTOR",
    "GITHUB_ACTOR_ID",
    "GITHUB_TRIGGERING_ACTOR",
  ]);
  if (
    !env ||
    Array.isArray(env) ||
    Object.entries(env).some(([key, value]) => !allowed.has(key) || typeof value !== "string")
  )
    throw new Error("patient_finance_input_invalid");
  const result = await runActivation(
    {
      mode: env.ACTIVATION_MODE ?? "preflight",
      sha: env.RELEASE_SHA,
      confirmation: env.ACTIVATION_CONFIRMATION,
      reason: env.ACTIVATION_REASON,
      suspension: suspensionInput(env),
    },
    productionAdapters(env),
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
