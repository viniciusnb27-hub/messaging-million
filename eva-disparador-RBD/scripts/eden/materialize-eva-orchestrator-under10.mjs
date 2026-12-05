#!/usr/bin/env node
import { execFileSync, spawnSync } from "node:child_process";
import { createHash } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import process from "node:process";
import { fileURLToPath } from "node:url";

const SCRIPT_DIR = path.dirname(fileURLToPath(import.meta.url));
const ROOT = path.resolve(SCRIPT_DIR, "../..");
const MANIFEST_PATH = path.join(
  ROOT,
  "docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json",
);
const SEAL_PATH = path.join(
  ROOT,
  "docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-MATERIALIZATION-SEAL.json",
);
const CANONICAL_PR156_POST_SQUASH_SHA = "ab05959f4ec3aae5074d086d3be9a4efa6f1138b";

const mode = process.argv[2] ?? "check";
const allowedModes = new Set(["check", "apply", "verify", "list"]);
if (!allowedModes.has(mode)) {
  console.error("usage: materialize-eva-orchestrator-under10.mjs check|apply|verify|list");
  process.exit(64);
}

function run(command, args = [], options = {}) {
  const result = spawnSync(command, args, {
    cwd: ROOT,
    encoding: "utf8",
    stdio: options.capture ? "pipe" : "inherit",
    env: process.env,
  });
  if (result.status !== 0 && !options.allowFailure) {
    const suffix = options.capture
      ? `\nstdout:\n${result.stdout ?? ""}\nstderr:\n${result.stderr ?? ""}`
      : "";
    throw new Error(`command_failed:${command} ${args.join(" ")}${suffix}`);
  }
  return result;
}

function capture(command, args = [], options = {}) {
  return execFileSync(command, args, {
    cwd: ROOT,
    encoding: "utf8",
    env: process.env,
    stdio: ["ignore", "pipe", options.allowStderr ? "inherit" : "pipe"],
  }).trim();
}

function loadManifest() {
  if (!existsSync(MANIFEST_PATH)) {
    throw new Error(`NO_GO_CAPSULE_MANIFEST_MISSING:${MANIFEST_PATH}`);
  }
  const parsed = JSON.parse(readFileSync(MANIFEST_PATH, "utf8"));
  if (parsed.status !== "SEALED_PREBUILD") {
    throw new Error("NO_GO_CAPSULE_NOT_SEALED");
  }
  if (parsed.budget?.hardCeilingSeconds !== 600) {
    throw new Error("NO_GO_CAPSULE_TIME_BUDGET_NOT_TEN_MINUTES");
  }
  if (parsed.legacyAgent?.promptMd5 !== "aa500f93f0a92232bad00a53ada8ff2e") {
    throw new Error("NO_GO_LEGACY_AGENT_HASH_MISMATCH_IN_MANIFEST");
  }
  if (parsed.externalEffects && Object.values(parsed.externalEffects).some(Boolean)) {
    throw new Error("NO_GO_CAPSULE_EXTERNAL_EFFECT_ENABLED");
  }
  return parsed;
}

const manifest = loadManifest();

function sha256(content) {
  return createHash("sha256").update(content).digest("hex");
}

function ensureDirFor(relativePath) {
  mkdirSync(path.dirname(path.join(ROOT, relativePath)), { recursive: true });
}

function writeText(relativePath, content) {
  ensureDirFor(relativePath);
  writeFileSync(path.join(ROOT, relativePath), content, "utf8");
}

function readText(relativePath) {
  return readFileSync(path.join(ROOT, relativePath), "utf8");
}

function gitObjectExists(spec) {
  const result = spawnSync("git", ["cat-file", "-e", spec], {
    cwd: ROOT,
    stdio: "ignore",
  });
  return result.status === 0;
}

function ensureSourceCommit(sourceName) {
  const source = manifest.sources[sourceName];
  if (!source) throw new Error(`NO_GO_UNKNOWN_SOURCE:${sourceName}`);
  if (gitObjectExists(`${source.sha}^{commit}`)) return;

  const attempts = [];
  if (source.pr) attempts.push(["fetch", "--no-tags", "origin", `pull/${source.pr}/head`]);
  if (source.branch) attempts.push(["fetch", "--no-tags", "origin", source.branch]);
  attempts.push(["fetch", "--no-tags", "origin", source.sha]);

  for (const args of attempts) {
    const result = run("git", args, { allowFailure: true, capture: true });
    if (result.status === 0 && gitObjectExists(`${source.sha}^{commit}`)) return;
  }
  throw new Error(`NO_GO_SOURCE_COMMIT_UNAVAILABLE:${sourceName}:${source.sha}`);
}

function gitShow(sourceName, sourcePath) {
  ensureSourceCommit(sourceName);
  const source = manifest.sources[sourceName];
  try {
    return capture("git", ["show", `${source.sha}:${sourcePath}`]);
  } catch (error) {
    throw new Error(`NO_GO_SOURCE_FILE_UNAVAILABLE:${sourceName}:${sourcePath}:${error.message}`);
  }
}

function assertCurrentBase() {
  run("git", ["fetch", "--no-tags", "origin", manifest.base.branch], {
    allowFailure: true,
    capture: true,
  });
  const remoteMain = capture("git", ["rev-parse", `origin/${manifest.base.branch}`]);
  const allowDrift = process.env.EVA_UNDER10_ALLOW_BASE_DRIFT === "1";
  if (remoteMain !== manifest.base.sha && !allowDrift) {
    throw new Error(`NO_GO_CAPSULE_DRIFT:expected=${manifest.base.sha}:actual=${remoteMain}`);
  }
  const result = spawnSync("git", ["merge-base", "--is-ancestor", manifest.base.sha, "HEAD"], {
    cwd: ROOT,
    stdio: "ignore",
  });
  if (result.status !== 0 && !allowDrift) {
    throw new Error("NO_GO_CAPSULE_BASE_NOT_ANCESTOR");
  }
}

function assertCleanWorktree() {
  if (process.env.EVA_UNDER10_ALLOW_DIRTY === "1") return;
  const status = capture("git", ["status", "--porcelain"]);
  if (status) throw new Error("NO_GO_CAPSULE_WORKTREE_NOT_CLEAN");
}

function assertPatchedTargetsUnchangedFromBase() {
  // The caller may select this immutable baseline only through the strict
  // post-merge envelope, which checks both ancestry and the explicit release
  // path allowlist before invoking this materializer.
  const base =
    process.env.EVA_UNDER10_POST_SQUASH_PATCH_BASE === "1"
      ? CANONICAL_PR156_POST_SQUASH_SHA
      : manifest.base.sha;
  const diff = capture("git", [
    "diff",
    "--name-only",
    `${base}..HEAD`,
    "--",
    ...manifest.patchedTargets,
  ]);
  if (diff) throw new Error(`NO_GO_CAPSULE_PATCH_TARGET_PRECHANGED:${diff.replaceAll("\n", ",")}`);
}

function copyImmutableSources() {
  for (const set of manifest.copySets) {
    for (const sourcePath of set.files) {
      const content = `${gitShow(set.source, sourcePath)}\n`;
      writeText(sourcePath, content);
    }
  }
  for (const rename of manifest.renames) {
    const content = `${gitShow(rename.source, rename.from)}\n`;
    writeText(rename.to, content);
  }
}

function buildPromptRegistry() {
  const entries = {};
  for (const [agentId, sourcePath] of Object.entries(manifest.promptSources)) {
    entries[agentId] = gitShow("salesAutonomyAuthority", sourcePath);
  }
  const content = `// Generated deterministically by the sealed EVA Orchestrator Under-10 capsule.\n// Source authority: ${manifest.sources.salesAutonomyAuthority.sha}\n\nexport const EVA_SALES_CONSTITUTION = ${JSON.stringify(entries.constitution)} as const;\n\nexport const EVA_SALES_AGENT_PROMPTS = ${JSON.stringify(
    Object.fromEntries(Object.entries(entries).filter(([key]) => key !== "constitution")),
    null,
    2,
  )} as const;\n\nexport type EvaSalesPromptAgentId = keyof typeof EVA_SALES_AGENT_PROMPTS;\n\nexport function composeEvaSalesPrompt(agentId: EvaSalesPromptAgentId, contextEnvelope: string): string {\n  return [EVA_SALES_CONSTITUTION, EVA_SALES_AGENT_PROMPTS[agentId], contextEnvelope].join("\\n\\n");\n}\n`;
  writeText("src/config/orchestrator/sales-prompts.ts", content);
}

function buildCanonicalSalesOrchestrator() {
  const content = `import { evaluateRuntimeMessageInShadow, type RuntimeConversationSnapshot } from "./shadow-hook";\nimport {\n  SALES_AGENT_CATALOG,\n  SALES_AGENT_IDS,\n  routeSalesIntent,\n  validateSalesAutonomyCatalog,\n  type SalesAgentId,\n  type SalesContextEnvelope,\n  type SalesIntent,\n} from "./sales-autonomy";\n\nexport const M0_TO_CANONICAL_AGENT: Readonly<Record<string, SalesAgentId>> = {\n  eva_reception_router: "eva_orchestrator",\n  eva_b2c_sales: "eva_sales_b2c",\n  eva_b2b_sales: "eva_sales_b2b",\n  eva_access_scheduling: "eva_access_scheduling",\n  eva_compliance_handoff: "eva_compliance_handoff",\n  legacy_specialist: "legacy_sales_monolith_v1",\n};\n\nexport type CanonicalSalesShadowInput = RuntimeConversationSnapshot & {\n  inboundOrigin?: "outbound" | "inbound" | "internal";\n  canonicalIntent?: SalesIntent;\n  customerKind?: SalesContextEnvelope["customerKind"];\n};\n\nexport type CanonicalSalesShadowOutput = {\n  shouldAffectLegacyFlow: false;\n  selectedAgent: SalesAgentId;\n  legacySelectedAgent: string;\n  auditorAgent: "eva_sales_auditor_shadow";\n  auditorCustomerEffect: false;\n  traceId: string;\n  intent: string;\n  reasonCodes: string[];\n  riskCodes: string[];\n  requestedTools: string[];\n};\n\nfunction inferCanonicalIntent(input: CanonicalSalesShadowInput, legacyIntent: string): SalesIntent {\n  if (input.canonicalIntent) return input.canonicalIntent;\n  const map: Record<string, SalesIntent> = {\n    price: "price",\n    plan: input.customerKind === "b2b" ? "b2b_purchase" : "b2c_purchase",\n    b2b: "b2b_purchase",\n    institutional: "b2b_purchase",\n    nr1: "b2b_purchase",\n    access: "access",\n    scheduling: "scheduling",\n    human: "human",\n    opt_out: "opt_out",\n    emergency: "emergency",\n    discount: "discount",\n    clinical_detail: "clinical_detail",\n    unknown: "unknown",\n  };\n  if (input.inboundOrigin === "outbound" && legacyIntent === "unknown") return "outbound_reply";\n  return map[legacyIntent] ?? "unknown";\n}\n\nexport function evaluateCanonicalSalesShadow(input: CanonicalSalesShadowInput): CanonicalSalesShadowOutput {\n  validateSalesAutonomyCatalog();\n  const legacy = evaluateRuntimeMessageInShadow(input);\n  const canonicalIntent = inferCanonicalIntent(input, legacy.intent);\n  const mappedLegacyAgent = M0_TO_CANONICAL_AGENT[legacy.selectedAgent] ?? "legacy_sales_monolith_v1";\n  const selectedAgent = routeSalesIntent({\n    intent: canonicalIntent,\n    customerKind: input.customerKind ?? (legacy.segment === "existing_patient" ? "existing_patient" : legacy.segment === "b2c" || legacy.segment === "mei_personal" ? "b2c" : legacy.segment === "unknown" ? "unknown" : "b2b"),\n    inboundOrigin: input.inboundOrigin ?? "inbound",\n    currentAgentId: mappedLegacyAgent,\n    enabledAgents: SALES_AGENT_IDS,\n  });\n\n  const definition = SALES_AGENT_CATALOG.find((agent) => agent.id === selectedAgent);\n  if (!definition) throw new Error(\`canonical_sales_agent_missing:\${selectedAgent}\`);\n\n  return {\n    shouldAffectLegacyFlow: false,\n    selectedAgent,\n    legacySelectedAgent: legacy.selectedAgent,\n    auditorAgent: "eva_sales_auditor_shadow",\n    auditorCustomerEffect: false,\n    traceId: legacy.traceId,\n    intent: canonicalIntent,\n    reasonCodes: [...legacy.reasonCodes, "CANONICAL_SALES_ALIAS_APPLIED"],\n    riskCodes: legacy.riskCodes,\n    requestedTools: legacy.requestedTools,\n  };\n}\n`;
  writeText("src/lib/orchestrator/sales-orchestrator.ts", content);
}

function buildDenoShadowRouter() {
  const content = `export const SALES_ORCHESTRATOR_MODES = ["off", "shadow", "fake", "canary", "active"] as const;\nexport type SalesOrchestratorMode = (typeof SALES_ORCHESTRATOR_MODES)[number];\n\nexport type SalesOrchestratorShadowInput = {\n  mode: string | null | undefined;\n  conversationId: string;\n  incomingMessageId: string;\n  tenantId: string | null;\n  message: string;\n  sourceKind: string;\n  consentStatus: string;\n  currentState: string;\n};\n\nexport type SalesOrchestratorShadowEvidence = {\n  shouldAffectLegacyFlow: false;\n  traceId: string;\n  mode: SalesOrchestratorMode;\n  selectedAgent: string;\n  auditorAgent: "eva_sales_auditor_shadow";\n  auditorCustomerEffect: false;\n  intent: string;\n  salesState: string;\n  reasonCodes: string[];\n  riskCodes: string[];\n  messageFingerprint: string;\n};\n\nconst normalize = (value: string): string => value.normalize("NFD").replace(/[\\u0300-\\u036f]/g, "").toLowerCase().trim();\n\nfunction includesAny(text: string, terms: readonly string[]): boolean {\n  return terms.some((term) => text.includes(term));\n}\n\nfunction fingerprint(value: string): string {\n  let hash = 2166136261;\n  for (let index = 0; index < value.length; index += 1) {\n    hash ^= value.charCodeAt(index);\n    hash = Math.imul(hash, 16777619);\n  }\n  return \`fnv1a32:\${(hash >>> 0).toString(16).padStart(8, "0")}\`;\n}\n\nfunction safeMode(value: string | null | undefined): SalesOrchestratorMode {\n  const normalized = normalize(value ?? "off");\n  return SALES_ORCHESTRATOR_MODES.includes(normalized as SalesOrchestratorMode) ? normalized as SalesOrchestratorMode : "off";\n}\n\nexport function evaluateSalesOrchestratorShadow(input: SalesOrchestratorShadowInput): SalesOrchestratorShadowEvidence {\n  const mode = safeMode(input.mode);\n  const text = normalize(input.message);\n  const reasonCodes: string[] = [];\n  const riskCodes: string[] = [];\n  let selectedAgent = "legacy_sales_monolith_v1";\n  let intent = "unknown";\n  let salesState = input.currentState || "NEW";\n\n  if (mode === "off") {\n    reasonCodes.push("LEGACY_BYPASS");\n  } else if (includesAny(text, ["pare", "sair", "nao quero", "não quero", "remover meu numero", "remover meu número"])) {\n    selectedAgent = "eva_compliance_handoff";\n    intent = "opt_out";\n    salesState = "OPT_OUT";\n    reasonCodes.push("OPT_OUT_REQUESTED");\n    riskCodes.push("OPT_OUT");\n  } else if (includesAny(text, ["humano", "pessoa", "atendente", "supervisor", "falar com alguem", "falar com alguém"])) {\n    selectedAgent = "eva_compliance_handoff";\n    intent = "human";\n    salesState = "HUMAN_REQUIRED";\n    reasonCodes.push("HUMAN_REQUESTED");\n    riskCodes.push("HUMAN_REQUEST");\n  } else if (includesAny(text, ["dor no peito", "falta de ar", "desmaio", "sangramento intenso", "emergencia", "emergência"])) {\n    selectedAgent = "eva_compliance_handoff";\n    intent = "emergency";\n    salesState = "HUMAN_REQUIRED";\n    reasonCodes.push("EMERGENCY_DETECTED");\n    riskCodes.push("EMERGENCY");\n  } else if (includesAny(text, ["ja sou paciente", "já sou paciente", "meu acesso", "entrar no portal", "agendar", "consulta marcada"])) {\n    selectedAgent = "eva_access_scheduling";\n    intent = includesAny(text, ["agendar", "consulta marcada"]) ? "scheduling" : "existing_patient";\n    salesState = "ENGAGED";\n    reasonCodes.push("EXISTING_PATIENT_DETECTED");\n  } else if (input.sourceKind.includes("outbound") || input.sourceKind.includes("campaign")) {\n    selectedAgent = input.consentStatus === "revoked" ? "eva_compliance_handoff" : "eva_outbound_acquisition";\n    intent = input.consentStatus === "revoked" ? "opt_out" : "outbound_reply";\n    salesState = input.consentStatus === "revoked" ? "OPT_OUT" : "ENGAGED";\n    reasonCodes.push(input.consentStatus === "revoked" ? "CONSENT_REVOKED" : "OUTBOUND_REPLY_DETECTED");\n  } else if (includesAny(text, ["empresa", "cnpj", "funcionarios", "funcionários", "vidas", "nr-1", "nr1", "rh", "beneficio", "benefício"])) {\n    selectedAgent = "eva_sales_b2b";\n    intent = "b2b_purchase";\n    salesState = "SEGMENTED";\n    reasonCodes.push("B2B_DETECTED");\n  } else {\n    selectedAgent = "eva_sales_b2c";\n    intent = includesAny(text, ["preco", "preço", "valor", "quanto custa"]) ? "price" : "b2c_purchase";\n    salesState = "SEGMENTED";\n    reasonCodes.push("B2C_DETECTED");\n  }\n\n  return {\n    shouldAffectLegacyFlow: false,\n    traceId: crypto.randomUUID(),\n    mode,\n    selectedAgent,\n    auditorAgent: "eva_sales_auditor_shadow",\n    auditorCustomerEffect: false,\n    intent,\n    salesState,\n    reasonCodes,\n    riskCodes,\n    messageFingerprint: fingerprint(text),\n  };\n}\n`;
  writeText("supabase/functions/_shared/sales-orchestrator-shadow.ts", content);
}

function buildUnder10Test() {
  const content = `import { describe, expect, it } from "vitest";\nimport { evaluateCanonicalSalesShadow } from "../../src/lib/orchestrator/sales-orchestrator";\n\nconst base = {\n  tenantId: "tenant-test",\n  conversationId: "conversation-test",\n  message: "Quero saber o valor do plano para minha família",\n  channel: "test" as const,\n  sourceKind: "inbound",\n  consentStatus: "granted" as const,\n  state: "NEW" as const,\n  inboundOrigin: "inbound" as const,\n  customerKind: "b2c" as const,\n};\n\ndescribe("sealed canonical sales orchestrator", () => {\n  it("keeps the legacy flow sovereign while routing B2C in shadow", () => {\n    const output = evaluateCanonicalSalesShadow(base);\n    expect(output.shouldAffectLegacyFlow).toBe(false);\n    expect(output.selectedAgent).toBe("eva_sales_b2c");\n    expect(output.auditorAgent).toBe("eva_sales_auditor_shadow");\n    expect(output.auditorCustomerEffect).toBe(false);\n  });\n\n  it("routes explicit human requests to compliance", () => {\n    const output = evaluateCanonicalSalesShadow({ ...base, message: "Quero falar com uma pessoa", canonicalIntent: "human" });\n    expect(output.selectedAgent).toBe("eva_compliance_handoff");\n    expect(output.shouldAffectLegacyFlow).toBe(false);\n  });\n\n  it("routes consented outbound replies to acquisition", () => {\n    const output = evaluateCanonicalSalesShadow({\n      ...base,\n      message: "Pode me explicar?",\n      sourceKind: "outbound_campaign",\n      inboundOrigin: "outbound",\n      canonicalIntent: "outbound_reply",\n      customerKind: "unknown",\n    });\n    expect(output.selectedAgent).toBe("eva_outbound_acquisition");\n  });\n});\n`;
  writeText("tests/unit/sales-orchestrator-under10.test.ts", content);
}

function buildMigration() {
  const content = `-- EVA Orchestrator Under-10 sealed shadow foundation.\n-- Additive only. Real sends, payments and production agent mutation remain OFF.\n\ncreate table if not exists public.eva_sales_agent_versions (\n  id uuid primary key default gen_random_uuid(),\n  logical_agent_id text not null,\n  version text not null,\n  prompt_sha256 text not null,\n  status text not null check (status in ('DRAFT','TESTED','APPROVED','SHADOW','CANARY','ACTIVE','RETIRED')),\n  customer_facing boolean not null default false,\n  customer_effects boolean not null default false,\n  config jsonb not null default '{}'::jsonb,\n  created_at timestamptz not null default now(),\n  created_by uuid null,\n  unique (logical_agent_id, version)\n);\n\ncreate table if not exists public.eva_sales_agent_bindings (\n  id uuid primary key default gen_random_uuid(),\n  empresa_id uuid null,\n  product_id text null,\n  channel text null,\n  logical_agent_id text not null,\n  agent_version_id uuid not null references public.eva_sales_agent_versions(id),\n  mode text not null default 'off' check (mode in ('off','shadow','fake','canary','active')),\n  rollout_percent numeric(5,2) not null default 0 check (rollout_percent >= 0 and rollout_percent <= 100),\n  external_effects_enabled boolean not null default false,\n  is_current boolean not null default false,\n  created_at timestamptz not null default now()\n);\n\ncreate table if not exists public.eva_orchestrator_shadow_traces (\n  id uuid primary key default gen_random_uuid(),\n  trace_id uuid not null unique,\n  empresa_id uuid null,\n  tenant_id text null,\n  conversation_id uuid not null,\n  incoming_message_id uuid null,\n  mode text not null check (mode in ('shadow','fake')),\n  selected_agent text not null,\n  auditor_agent text not null default 'eva_sales_auditor_shadow',\n  auditor_customer_effect boolean not null default false check (auditor_customer_effect = false),\n  should_affect_legacy_flow boolean not null default false check (should_affect_legacy_flow = false),\n  intent text not null,\n  sales_state text not null,\n  reason_codes text[] not null default '{}',\n  risk_codes text[] not null default '{}',\n  message_fingerprint text not null,\n  source_sha text not null,\n  created_at timestamptz not null default now()\n);\n\ncreate table if not exists public.eva_sales_state_events (\n  id uuid primary key default gen_random_uuid(),\n  conversation_id uuid not null,\n  opportunity_id uuid null,\n  from_state text null,\n  to_state text not null,\n  reason_code text not null,\n  agent_id text not null,\n  trace_id uuid not null,\n  effect_outcome text not null default 'not_started' check (effect_outcome in ('not_started','confirmed','rejected','unknown')),\n  receipt_ref text null,\n  created_at timestamptz not null default now(),\n  unique (conversation_id, trace_id, to_state)\n);\n\ncreate table if not exists public.eva_sales_eval_results (\n  id uuid primary key default gen_random_uuid(),\n  trace_id uuid null,\n  eval_case_id text not null,\n  agent_id text not null,\n  score numeric(6,3) not null check (score >= 0 and score <= 1),\n  findings jsonb not null default '[]'::jsonb,\n  customer_effect boolean not null default false check (customer_effect = false),\n  source_sha text not null,\n  created_at timestamptz not null default now()\n);\n\nalter table public.eva_sales_agent_versions enable row level security;\nalter table public.eva_sales_agent_bindings enable row level security;\nalter table public.eva_orchestrator_shadow_traces enable row level security;\nalter table public.eva_sales_state_events enable row level security;\nalter table public.eva_sales_eval_results enable row level security;\n\nrevoke all on public.eva_sales_agent_versions from anon, authenticated;\nrevoke all on public.eva_sales_agent_bindings from anon, authenticated;\nrevoke all on public.eva_orchestrator_shadow_traces from anon, authenticated;\nrevoke all on public.eva_sales_state_events from anon, authenticated;\nrevoke all on public.eva_sales_eval_results from anon, authenticated;\n\ncreate index if not exists idx_eva_shadow_traces_conversation_created\n  on public.eva_orchestrator_shadow_traces (conversation_id, created_at desc);\ncreate index if not exists idx_eva_sales_state_events_conversation_created\n  on public.eva_sales_state_events (conversation_id, created_at desc);\ncreate unique index if not exists uq_eva_sales_current_binding_scope\n  on public.eva_sales_agent_bindings (coalesce(empresa_id, '00000000-0000-0000-0000-000000000000'::uuid), coalesce(product_id, ''), coalesce(channel, ''), logical_agent_id)\n  where is_current;\n\ncomment on table public.eva_orchestrator_shadow_traces is 'Shadow-only decisions. The database enforces zero effect on the legacy customer flow.';\ncomment on column public.eva_sales_agent_bindings.external_effects_enabled is 'Must remain false until a separate explicit GO authorizes a canary or active binding.';\n`;
  writeText("supabase/migrations/20260818073000_eva_orchestrator_sales_shadow.sql", content);
}

function buildPgTap() {
  const content = `begin;\nselect plan(10);\n\nselect has_table('public', 'eva_sales_agent_versions', 'agent versions table exists');\nselect has_table('public', 'eva_sales_agent_bindings', 'agent bindings table exists');\nselect has_table('public', 'eva_orchestrator_shadow_traces', 'shadow traces table exists');\nselect has_table('public', 'eva_sales_state_events', 'sales state events table exists');\nselect has_table('public', 'eva_sales_eval_results', 'sales eval results table exists');\nselect col_is_pk('public', 'eva_orchestrator_shadow_traces', 'id', 'shadow trace has primary key');\nselect col_not_null('public', 'eva_orchestrator_shadow_traces', 'should_affect_legacy_flow', 'legacy effect flag is mandatory');\nselect col_not_null('public', 'eva_orchestrator_shadow_traces', 'auditor_customer_effect', 'auditor effect flag is mandatory');\nselect policies_are('public', 'eva_orchestrator_shadow_traces', array[]::text[], 'no browser policy exposes shadow traces');\nselect policies_are('public', 'eva_sales_agent_bindings', array[]::text[], 'no browser policy exposes bindings');\n\nselect * from finish();\nrollback;\n`;
  writeText("supabase/tests/database/eva_orchestrator_sales_shadow.test.sql", content);
}

function replaceOnce(content, needle, replacement, label) {
  const index = content.indexOf(needle);
  if (index < 0) throw new Error(`NO_GO_CAPSULE_PATCH_ANCHOR_MISSING:${label}`);
  if (content.indexOf(needle, index + needle.length) >= 0) {
    throw new Error(`NO_GO_CAPSULE_PATCH_ANCHOR_AMBIGUOUS:${label}`);
  }
  return `${content.slice(0, index)}${replacement}${content.slice(index + needle.length)}`;
}

function appendMarkedSection(relativePath, marker, section) {
  let content = readText(relativePath);
  if (content.includes(marker)) return;
  content = `${content.trimEnd()}\n\n${section.trim()}\n`;
  writeText(relativePath, content);
}

function patchPackageJson() {
  const relativePath = "package.json";
  const parsed = JSON.parse(readText(relativePath));
  parsed.scripts ??= {};
  parsed.scripts["orchestrator:under10:check"] =
    "node scripts/eden/materialize-eva-orchestrator-under10.mjs check";
  parsed.scripts["orchestrator:under10:apply"] =
    "node scripts/eden/materialize-eva-orchestrator-under10.mjs apply";
  parsed.scripts["orchestrator:under10:verify"] =
    "bash scripts/eden/eva-orchestrator-under10.sh verify";
  parsed.scripts["test:orchestrator"] =
    "vitest run tests/unit/orchestrator-*.test.ts tests/integration/orchestrator-*.test.ts tests/unit/sales-autonomy-under10.test.ts tests/unit/sales-orchestrator-under10.test.ts";
  writeText(relativePath, `${JSON.stringify(parsed, null, 2)}\n`);
}

function patchEnv(relativePath) {
  if (!existsSync(path.join(ROOT, relativePath))) return;
  appendMarkedSection(
    relativePath,
    "# EVA_ORCHESTRATOR_UNDER10_CAPSULE",
    `# EVA_ORCHESTRATOR_UNDER10_CAPSULE\nEVA_ORCHESTRATOR_MODE=off\nEVA_SALES_AUTONOMY_MODE=off\nEVA_SALES_AUTONOMY_REAL_EFFECTS=false\nEVA_SALES_AUTONOMY_CANARY_PERCENT=0\nEVA_SALES_AUTONOMY_LEGACY_AGENT_ID=6bffe308-48d7-45d6-84ab-883035fe3231\nEVA_SALES_AUTONOMY_LEGACY_PROMPT_MD5=aa500f93f0a92232bad00a53ada8ff2e`,
  );
}

function patchCanonicalPointers() {
  appendMarkedSection(
    "AGENTS.md",
    "## Sealed EVA Orchestrator Under-10 capsule",
    `## Sealed EVA Orchestrator Under-10 capsule\n\nBefore editing the EVA orchestration or autonomous-sales runtime, also read:\n\n- \`docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md\`;\n- \`docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json\`;\n- \`docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-CODEX-EXECUTION-PROMPT-20260818.md\`.\n\nRun \`bash scripts/eden/eva-orchestrator-under10.sh check\`. The capsule is selective-harvest only, default-off, preserves the legacy agent by ID/hash, and must fail closed on base or hotspot drift.`,
  );
  appendMarkedSection(
    "docs/eden/README.md",
    "## Cápsula selada da Orquestra Under-10",
    `## Cápsula selada da Orquestra Under-10\n\nA autonomia comercial e a Orquestra multiagente possuem uma cápsula determinística que preserva integralmente os prebuilds M0/M1, o catálogo canônico de oito agentes, prompts, evals, contratos, migrations e testes. Ela permanece \`off\` por padrão e reduz a execução final do Codex a materialização, checks dirigidos e evidência.\n\n\`docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md\`\n\`docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json\`\n\`bash scripts/eden/eva-orchestrator-under10.sh check\``,
  );
}

function patchMachineAuthority() {
  const relativePath = "docs/eden/specs/eva-final-business-operating-system-20260818.yaml";
  let content = readText(relativePath);
  if (!content.includes("orchestrator_under10_capsule:")) {
    const anchor = "mandatory_components:\n";
    content = replaceOnce(
      content,
      anchor,
      `${anchor}  orchestrator_under10_capsule: docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md\n  orchestrator_under10_manifest: docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json\n`,
      "machine_mandatory_components",
    );
    content = `${content.trimEnd()}\n\norchestrator_under10_capsule:\n  status: SEALED_PREBUILD\n  final_direct_execution_hard_ceiling_seconds: 600\n  default_mode: off\n  allowed_without_separate_go: [off, shadow, fake]\n  legacy_agent_id: 6bffe308-48d7-45d6-84ab-883035fe3231\n  legacy_prompt_md5: aa500f93f0a92232bad00a53ada8ff2e\n  customer_facing_agent_limit: 1\n  auditor_customer_effects: false\n  real_send: false\n  real_payment: false\n  materializer: scripts/eden/materialize-eva-orchestrator-under10.mjs\n  runner: scripts/eden/eva-orchestrator-under10.sh\n`;
  }
  writeText(relativePath, content);
}

function patchSuperiorRunner() {
  const relativePath = "scripts/eden/eva-final-business-operating-system.sh";
  let content = readText(relativePath);
  if (content.includes("ORCHESTRATOR_UNDER10_RUNNER=")) return;

  const securityMatch = content.match(/^SECURITY=.*$/m);
  if (!securityMatch) throw new Error("NO_GO_CAPSULE_PATCH_ANCHOR_MISSING:runner_security_var");
  content = content.replace(
    securityMatch[0],
    `${securityMatch[0]}\nORCHESTRATOR_UNDER10_AUTHORITY="docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md"\nORCHESTRATOR_UNDER10_MACHINE="docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json"\nORCHESTRATOR_UNDER10_RUNNER="scripts/eden/eva-orchestrator-under10.sh"`,
  );

  const requiredAnchor = '  "$SECURITY"\n)';
  content = replaceOnce(
    content,
    requiredAnchor,
    '  "$SECURITY"\n  "$ORCHESTRATOR_UNDER10_AUTHORITY"\n  "$ORCHESTRATOR_UNDER10_MACHINE"\n  "$ORCHESTRATOR_UNDER10_RUNNER"\n)',
    "runner_required_array",
  );

  const detailedAnchor = 'bash "$DETAIL_RUNNER" check';
  content = replaceOnce(
    content,
    detailedAnchor,
    'bash "$ORCHESTRATOR_UNDER10_RUNNER" check\n\n# Run the detailed package/prebuild integrity checker.\nbash "$DETAIL_RUNNER" check',
    "runner_detail_call",
  );

  writeText(relativePath, content);
}

function patchProcessMessageWorker() {
  const relativePath = "supabase/functions/process-message-worker/index.ts";
  let content = readText(relativePath);
  if (content.includes("evaluateSalesOrchestratorShadow")) return;

  const importAnchor = '} from "../_shared/request-security.ts";';
  content = replaceOnce(
    content,
    importAnchor,
    `${importAnchor}\nimport { evaluateSalesOrchestratorShadow } from "../_shared/sales-orchestrator-shadow.ts";`,
    "worker_import",
  );

  content = replaceOnce(
    content,
    '.select("id")\n    .eq("id", job.incoming_message_id)',
    '.select("id, content")\n    .eq("id", job.incoming_message_id)',
    "worker_message_content",
  );

  const insertionAnchor = `  if (historyError) {\n    await markFailed(supabase, job, workerId, "history_load_failed");\n    return "failed";\n  }\n\n  const processUrl = \`${"${projectUrl}"}/functions/v1/process-message\`;`;
  const insertion = `  if (historyError) {\n    await markFailed(supabase, job, workerId, "history_load_failed");\n    return "failed";\n  }\n\n  const salesOrchestratorMode = Deno.env.get("EVA_SALES_AUTONOMY_MODE") ?? "off";\n  if (salesOrchestratorMode === "shadow" || salesOrchestratorMode === "fake") {\n    try {\n      const shadowEvidence = evaluateSalesOrchestratorShadow({\n        mode: salesOrchestratorMode,\n        conversationId: conversation.id,\n        incomingMessageId: incomingMessage.id,\n        tenantId: agent.user_id ?? null,\n        message: typeof incomingMessage.content === "string" ? incomingMessage.content : "",\n        sourceKind: "process_message_worker",\n        consentStatus: "unknown",\n        currentState: conversation.status ?? "NEW",\n      });\n\n      const { error: shadowTraceError } = await supabase\n        .from("eva_orchestrator_shadow_traces")\n        .insert({\n          trace_id: shadowEvidence.traceId,\n          tenant_id: shadowEvidence.tenantId ?? null,\n          conversation_id: conversation.id,\n          incoming_message_id: incomingMessage.id,\n          mode: shadowEvidence.mode,\n          selected_agent: shadowEvidence.selectedAgent,\n          auditor_agent: shadowEvidence.auditorAgent,\n          auditor_customer_effect: false,\n          should_affect_legacy_flow: false,\n          intent: shadowEvidence.intent,\n          sales_state: shadowEvidence.salesState,\n          reason_codes: shadowEvidence.reasonCodes,\n          risk_codes: shadowEvidence.riskCodes,\n          message_fingerprint: shadowEvidence.messageFingerprint,\n          source_sha: "${manifest.sources.orchestratorM1AndSeller.sha}",\n        });\n\n      logEvent("process_message_worker_orchestrator_shadow", {\n        job_id: job.id,\n        trace_id: shadowEvidence.traceId,\n        selected_agent: shadowEvidence.selectedAgent,\n        intent: shadowEvidence.intent,\n        persisted: !shadowTraceError,\n        should_affect_legacy_flow: false,\n      });\n    } catch (_) {\n      logEvent("process_message_worker_orchestrator_shadow_failed_open", {\n        job_id: job.id,\n        should_affect_legacy_flow: false,\n      });\n    }\n  }\n\n  const processUrl = \`${"${projectUrl}"}/functions/v1/process-message\`;`;
  content = replaceOnce(content, insertionAnchor, insertion, "worker_shadow_insertion");
  writeText(relativePath, content);
}

function patchFiles() {
  patchPackageJson();
  patchEnv(".env.example");
  patchEnv(".env.production.example");
  patchCanonicalPointers();
  patchMachineAuthority();
  patchSuperiorRunner();
  patchProcessMessageWorker();
}

function materializedPaths() {
  const paths = new Set();
  for (const set of manifest.copySets) for (const file of set.files) paths.add(file);
  for (const rename of manifest.renames) paths.add(rename.to);
  for (const file of manifest.generatedTargets) paths.add(file);
  for (const file of manifest.patchedTargets) paths.add(file);
  paths.add("docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json");
  paths.add("scripts/eden/materialize-eva-orchestrator-under10.mjs");
  paths.add("scripts/eden/eva-orchestrator-under10.sh");
  paths.add("docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md");
  paths.add("docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-CODEX-EXECUTION-PROMPT-20260818.md");
  return [...paths].sort();
}

function buildSeal() {
  const files = [];
  for (const relativePath of materializedPaths()) {
    const absolutePath = path.join(ROOT, relativePath);
    if (!existsSync(absolutePath))
      throw new Error(`NO_GO_MATERIALIZED_FILE_MISSING:${relativePath}`);
    const content = readFileSync(absolutePath);
    files.push({ path: relativePath, sha256: sha256(content), bytes: content.byteLength });
  }
  const seal = {
    schemaVersion: 1,
    capsuleId: manifest.id,
    status: "MATERIALIZED",
    createdAt: new Date().toISOString(),
    base: manifest.base,
    sources: Object.fromEntries(
      Object.entries(manifest.sources).map(([name, source]) => [name, source.sha]),
    ),
    legacyAgent: manifest.legacyAgent,
    externalEffects: manifest.externalEffects,
    fileCount: files.length,
    files,
  };
  writeText(path.relative(ROOT, SEAL_PATH), `${JSON.stringify(seal, null, 2)}\n`);
  return seal;
}

function verifySeal() {
  if (!existsSync(SEAL_PATH)) throw new Error("NO_GO_MATERIALIZATION_SEAL_MISSING");
  const seal = JSON.parse(readFileSync(SEAL_PATH, "utf8"));
  if (seal.capsuleId !== manifest.id)
    throw new Error("NO_GO_MATERIALIZATION_SEAL_CAPSULE_MISMATCH");
  if (seal.legacyAgent.promptMd5 !== manifest.legacyAgent.promptMd5) {
    throw new Error("NO_GO_LEGACY_AGENT_CHANGED");
  }
  for (const file of seal.files) {
    const absolutePath = path.join(ROOT, file.path);
    if (!existsSync(absolutePath)) throw new Error(`NO_GO_SEALED_FILE_MISSING:${file.path}`);
    const actual = sha256(readFileSync(absolutePath));
    if (actual !== file.sha256) throw new Error(`NO_GO_SEALED_FILE_DRIFT:${file.path}`);
  }
  console.log(`EVA_ORCHESTRATOR_UNDER10_SEAL_VALID:${seal.fileCount}`);
}

function checkSourcePaths() {
  for (const set of manifest.copySets) {
    ensureSourceCommit(set.source);
    const source = manifest.sources[set.source];
    for (const file of set.files) {
      if (!gitObjectExists(`${source.sha}:${file}`)) {
        throw new Error(`NO_GO_SOURCE_FILE_UNAVAILABLE:${set.source}:${file}`);
      }
    }
  }
  for (const rename of manifest.renames) {
    ensureSourceCommit(rename.source);
    const source = manifest.sources[rename.source];
    if (!gitObjectExists(`${source.sha}:${rename.from}`)) {
      throw new Error(`NO_GO_SOURCE_FILE_UNAVAILABLE:${rename.source}:${rename.from}`);
    }
  }
}

function check() {
  assertCurrentBase();
  checkSourcePaths();
  const agentSet = new Set(manifest.canonicalAgents);
  if (agentSet.size !== 8 || !agentSet.has("eva_sales_auditor_shadow")) {
    throw new Error("NO_GO_CANONICAL_AGENT_CATALOG_INCOMPLETE");
  }
  if (manifest.modes.default !== "off") throw new Error("NO_GO_CAPSULE_DEFAULT_NOT_OFF");
  if (!manifest.invariants.includes("CUSTOMER_FACING_AGENT_LIMIT_ONE")) {
    throw new Error("NO_GO_CAPSULE_CUSTOMER_AGENT_LIMIT_MISSING");
  }
  console.log("EVA_ORCHESTRATOR_UNDER10_CAPSULE_CHECK_PASS");
  console.log(`BASE:${manifest.base.sha}`);
  console.log(
    `SOURCES:${Object.values(manifest.sources)
      .map((source) => source.sha)
      .join(",")}`,
  );
  console.log(`AGENTS:${manifest.canonicalAgents.length}`);
  console.log(`HARD_CEILING_SECONDS:${manifest.budget.hardCeilingSeconds}`);
  console.log("EXTERNAL_EFFECTS:OFF");
}

function apply() {
  assertCurrentBase();
  assertCleanWorktree();
  assertPatchedTargetsUnchangedFromBase();
  checkSourcePaths();
  copyImmutableSources();
  buildPromptRegistry();
  buildCanonicalSalesOrchestrator();
  buildDenoShadowRouter();
  buildUnder10Test();
  buildMigration();
  buildPgTap();
  patchFiles();
  const seal = buildSeal();
  console.log("EVA_ORCHESTRATOR_UNDER10_MATERIALIZED");
  console.log(`FILES:${seal.fileCount}`);
  console.log(`SEAL:${path.relative(ROOT, SEAL_PATH)}`);
  console.log("DEFAULT_MODE:off");
  console.log("LEGACY_FLOW:SOVEREIGN");
  console.log("EXTERNAL_EFFECTS:OFF");
}

function list() {
  console.log(
    JSON.stringify(
      {
        id: manifest.id,
        base: manifest.base,
        sources: manifest.sources,
        copyFiles: manifest.copySets.reduce((total, set) => total + set.files.length, 0),
        generatedTargets: manifest.generatedTargets,
        patchedTargets: manifest.patchedTargets,
        agents: manifest.canonicalAgents,
      },
      null,
      2,
    ),
  );
}

try {
  if (mode === "check") check();
  else if (mode === "apply") apply();
  else if (mode === "verify") verifySeal();
  else list();
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
