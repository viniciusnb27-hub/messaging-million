#!/usr/bin/env node
import { createHash } from "node:crypto";
import { existsSync, readFileSync, readdirSync } from "node:fs";

const manifestPath = "docs/eden/specs/eva-eden-brain-under5-20260818.json";
const boundaryMigration = "supabase/migrations/20260818235900_eden_clevel_read_boundary.sql";
if (!existsSync(manifestPath)) throw new Error("NO_GO_EDEN_MANIFEST_MISSING");
const manifest = JSON.parse(readFileSync(manifestPath, "utf8"));
const missing = [...manifest.requiredFiles, ...manifest.patchedFiles].filter(
  (path) => !existsSync(path),
);
if (missing.length) throw new Error(`NO_GO_EDEN_REQUIRED_FILES_MISSING:${missing.join(",")}`);

const checks = [
  ["src/components/eva/nav.ts", 'title: "Éden"'],
  ["src/components/eva/nav.ts", 'href: "/eden"'],
  ["src/components/AppSidebar.tsx", '"/eden"'],
  ["src/App.tsx", 'path="/eden/*"'],
  ["src/App.tsx", "EdenWorkspaceShell"],
  ["src/pages/EdenPage.tsx", "confiança"],
  ["src/pages/EdenPage.tsx", "Proveniência"],
  ["src/pages/EdenPage.tsx", "DRY RUN ONLY"],
  ["supabase/functions/eden-runtime/index.ts", "requireUser(request)"],
  ["supabase/functions/eden-runtime/index.ts", "ownerCLevel"],
  ["supabase/functions/eden-runtime/index.ts", "externalEffects: false"],
  ["supabase/functions/eden-sync/index.ts", "requireInternalRequest(request)"],
  [
    "supabase/functions/eden-embedding-worker/index.ts",
    "requireInternalOrServiceRoleRequest(request)",
  ],
  ["supabase/migrations/20260818190000_eden_runtime_brain.sql", "extensions.vector(768)"],
  [
    "supabase/migrations/20260818190000_eden_runtime_brain.sql",
    "to_tsvector('portuguese'::regconfig",
  ],
  ["supabase/migrations/20260818190000_eden_runtime_brain.sql", "as restrictive"],
  ["supabase/migrations/20260818190000_eden_runtime_brain.sql", "to service_role"],
  [
    "supabase/migrations/20260818190100_eden_runtime_observer.sql",
    "private.eva_eden_runtime_observe_internal",
  ],
  ["supabase/migrations/20260818190100_eden_runtime_observer.sql", "security invoker"],
  ["supabase/migrations/20260818190200_eden_canonical_scope.sql", "security invoker"],
  [
    "supabase/migrations/20260818190300_eden_embedding_queue_api.sql",
    "private.eva_eden_enqueue_embedding_internal",
  ],
  ["supabase/migrations/20260818190300_eden_embedding_queue_api.sql", "security invoker"],
  [boundaryMigration, "membership.role::text in ('admin', 'c_level')"],
  [boundaryMigration, "revoke all on function private.eva_eden_can_read(uuid) from public"],
  ["supabase/config.toml", "[functions.eden-runtime]"],
  ["supabase/config.toml", "[functions.eden-sync]"],
  ["supabase/config.toml", "[functions.eden-embedding-worker]"],
];

for (const [path, needle] of checks) {
  const content = readFileSync(path, "utf8");
  if (!content.includes(needle)) throw new Error(`NO_GO_EDEN_CONTRACT_MISSING:${path}:${needle}`);
}

const authBoundary = readFileSync(boundaryMigration, "utf8");
if (authBoundary.includes("'operator'")) {
  throw new Error("NO_GO_EDEN_OPERATOR_DIRECT_READ_ALLOWED");
}

const forbiddenParallelArtifacts = manifest.forbiddenParallelArtifacts || [];
for (const path of forbiddenParallelArtifacts) {
  if (existsSync(path)) {
    throw new Error(`NO_GO_EDEN_PARALLEL_AUTHORITY_ARTIFACT:${path}`);
  }
}

const migrationProbe = readdirSync("supabase/migrations").filter((name) =>
  /eden.*brain/i.test(name),
);
for (const name of migrationProbe) {
  if (name === "20260818190000_eden_runtime_brain.sql") continue;
  if (name === "20260818189900_eden_knowledge_foundation.sql") continue;
  if (name === "20260818235900_eden_clevel_read_boundary.sql") continue;
  const body = readFileSync(`supabase/migrations/${name}`, "utf8");
  if (
    /extensions\.vector\(1536\)|create table if not exists public\.eden_(runtime|query|canonical|drift)/i.test(
      body,
    )
  ) {
    throw new Error(`NO_GO_EDEN_PARALLEL_SCHEMA_DETECTED:${name}`);
  }
}

const allMigrationFiles = readdirSync("supabase/migrations").filter((name) =>
  /^\d+_.*\.sql$/.test(name),
);
const versionOwners = new Map();
for (const name of allMigrationFiles) {
  const version = name.split("_")[0];
  const prior = versionOwners.get(version);
  if (prior) {
    throw new Error(`NO_GO_EDEN_DUPLICATE_MIGRATION_VERSION:${version}:${prior}:${name}`);
  }
  versionOwners.set(version, name);
}

const migrationPaths = manifest.requiredFiles.filter(
  (path) => path.startsWith("supabase/migrations/") && path.endsWith(".sql"),
);
for (const path of migrationPaths) {
  const content = readFileSync(path, "utf8");
  const publicFunctionBlocks = content.matchAll(
    /create\s+or\s+replace\s+function\s+public\.[\s\S]*?(?=\ncreate\s+or\s+replace\s+function|\nrevoke\s|\ncommit;|$)/gi,
  );
  for (const match of publicFunctionBlocks) {
    if (/security\s+definer/i.test(match[0])) {
      throw new Error(`NO_GO_EDEN_PUBLIC_SECURITY_DEFINER:${path}`);
    }
  }
}

const frontendFiles = [
  "src/pages/EdenPage.tsx",
  "src/hooks/useEdenRuntime.ts",
  "src/lib/eden/types.ts",
  "src/components/eva/EdenWorkspaceShell.tsx",
];
for (const path of frontendFiles) {
  const content = readFileSync(path, "utf8");
  if (/SUPABASE_SERVICE_ROLE_KEY|service_role/i.test(content)) {
    throw new Error(`NO_GO_EDEN_SERVICE_ROLE_IN_BROWSER:${path}`);
  }
}

const runtime = readFileSync("supabase/functions/eden-runtime/index.ts", "utf8");
for (const forbidden of [
  'functions.invoke("start-blast"',
  'functions.invoke("blast-processor"',
  'functions.invoke("commission-financial"',
  'functions.invoke("erp-crm-command"',
  'functions.invoke("process-message"',
]) {
  if (runtime.includes(forbidden)) throw new Error(`NO_GO_EDEN_EXTERNAL_EFFECT_PATH:${forbidden}`);
}

const sealPaths = [manifestPath, ...manifest.requiredFiles, ...manifest.patchedFiles].sort();
const seal = createHash("sha256");
for (const path of sealPaths) {
  seal.update(path);
  seal.update("\0");
  seal.update(readFileSync(path));
  seal.update("\0");
}

console.log(
  JSON.stringify({
    result: "EDEN_BRAIN_PREBUILD_SEAL_PASS",
    target: manifest.target,
    hardCeilingSeconds: manifest.hardCeilingSeconds,
    files: sealPaths.length,
    sha256: seal.digest("hex"),
    externalEffects: false,
    accessAuthority: "OWNER_C_LEVEL_SERVER_DERIVED",
    operatorDirectRead: false,
    publicSecurityDefiner: false,
    duplicateMigrationVersion: false,
    parallelBrainAuthority: false,
    forbiddenParallelArtifactsChecked: forbiddenParallelArtifacts.length,
    embeddingDimensions: manifest.search?.embeddingDimensions,
    migrationFilesScanned: allMigrationFiles.length,
  }),
);
