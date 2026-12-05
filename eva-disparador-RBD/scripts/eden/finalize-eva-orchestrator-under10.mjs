#!/usr/bin/env node
import { createHash } from "node:crypto";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "../..");
const MANIFEST_PATH = path.join(
  ROOT,
  "docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json",
);
const SEAL_RELATIVE = "docs/eden/evidence/EDEN-EVA-ORCHESTRATOR-UNDER10-MATERIALIZATION-SEAL.json";
const SEAL_PATH = path.join(ROOT, SEAL_RELATIVE);
const manifest = JSON.parse(readFileSync(MANIFEST_PATH, "utf8"));
const POST_BUILD_NORMALIZATION_TARGETS = [
  "src/routes/[.mcp]/invoke-tool/$tool.ts",
  "src/routes/[.mcp]/list-tools.ts",
  "src/routes/[.well-known]/oauth-protected-resource.ts",
  "src/routes/mcp.ts",
];

function sha256(content) {
  return createHash("sha256").update(content).digest("hex");
}

function read(relativePath) {
  return readFileSync(path.join(ROOT, relativePath), "utf8");
}

function write(relativePath, content) {
  writeFileSync(path.join(ROOT, relativePath), content, "utf8");
}

function replaceRequired(content, from, to, label) {
  if (!content.includes(from)) {
    if (content.includes(to)) return content;
    throw new Error(`NO_GO_UNDER10_FINALIZER_ANCHOR_MISSING:${label}`);
  }
  return content.replace(from, to);
}

function fixSalesAutonomyTestImport() {
  const target = "tests/unit/sales-autonomy-under10.test.ts";
  let content = read(target);
  content = replaceRequired(
    content,
    'from "./runtime-prebuild";',
    'from "../../src/lib/orchestrator/sales-autonomy";',
    "sales_autonomy_test_import",
  );
  write(target, content);
}

function fixDenoShadowEvidenceShape() {
  const target = "supabase/functions/_shared/sales-orchestrator-shadow.ts";
  let content = read(target);
  content = replaceRequired(
    content,
    "  traceId: string;\n  mode: SalesOrchestratorMode;",
    "  traceId: string;\n  tenantId: string | null;\n  mode: SalesOrchestratorMode;",
    "deno_shadow_tenant_type",
  );
  content = replaceRequired(
    content,
    "    traceId: crypto.randomUUID(),\n    mode,",
    "    traceId: crypto.randomUUID(),\n    tenantId: input.tenantId,\n    mode,",
    "deno_shadow_tenant_value",
  );
  write(target, content);
}

function materializedPaths() {
  const paths = new Set();
  for (const set of manifest.copySets) {
    for (const file of set.files) paths.add(file);
  }
  for (const rename of manifest.renames) paths.add(rename.to);
  for (const file of manifest.generatedTargets) {
    if (file !== SEAL_RELATIVE) paths.add(file);
  }
  for (const file of manifest.patchedTargets) paths.add(file);
  for (const file of POST_BUILD_NORMALIZATION_TARGETS) paths.add(file);
  for (const file of [
    "docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json",
    "docs/eden/specs/eva-orchestrator-under10-postmerge-override-20260818.json",
    "scripts/eden/materialize-eva-orchestrator-under10.mjs",
    "scripts/eden/materialize-eva-orchestrator-under10-postmerge.mjs",
    "scripts/eden/finalize-eva-orchestrator-under10.mjs",
    "scripts/eden/eva-orchestrator-under10.sh",
    "scripts/eden/eva-orchestrator-under10-final.sh",
    "scripts/eden/eva-orchestrator-under10-postmerge-final.sh",
    "scripts/eden/normalize-eva-orchestrator-under10-postbuild.sh",
    "docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md",
    "docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-CODEX-EXECUTION-PROMPT-20260818.md",
    "docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-OVERRIDE-20260818.md",
    "docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-POSTMERGE-CODEX-PROMPT-20260818.md",
    "docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SOURCE-NORMALIZED-20260818.md",
    "docs/eden/prebuild/orchestrator-under10/README.md",
    ".github/workflows/eva-orchestrator-under10-capsule.yml",
    ".github/workflows/eva-orchestrator-under10-source-format.yml",
    ".github/workflows/eva-orchestrator-under10-precertify.yml",
    ".github/workflows/eva-orchestrator-under10-postmerge-precertify.yml",
  ]) {
    paths.add(file);
  }
  return [...paths].sort();
}

function rebuildSeal() {
  const files = materializedPaths().map((relativePath) => {
    const absolutePath = path.join(ROOT, relativePath);
    if (!existsSync(absolutePath)) {
      throw new Error(`NO_GO_UNDER10_FINALIZER_FILE_MISSING:${relativePath}`);
    }
    const content = readFileSync(absolutePath);
    return {
      path: relativePath,
      sha256: sha256(content),
      bytes: content.byteLength,
    };
  });

  const seal = {
    schemaVersion: 6,
    capsuleId: manifest.id,
    status: "MATERIALIZED_FINALIZED_POST_BUILD_NORMALIZED_AND_POSTMERGE_GUARDED",
    createdAt: new Date().toISOString(),
    base: manifest.base,
    sources: Object.fromEntries(
      Object.entries(manifest.sources).map(([name, source]) => [name, source.sha]),
    ),
    legacyAgent: manifest.legacyAgent,
    externalEffects: manifest.externalEffects,
    postBuildNormalizationTargets: POST_BUILD_NORMALIZATION_TARGETS,
    postMergeGuarded: true,
    postMergeRunner: "scripts/eden/eva-orchestrator-under10-postmerge-final.sh",
    evidenceExcludedFromCodeSeal: true,
    selfExcludedFromHashSet: true,
    fileCount: files.length,
    files,
  };
  writeFileSync(SEAL_PATH, `${JSON.stringify(seal, null, 2)}\n`, "utf8");
  return seal;
}

try {
  fixSalesAutonomyTestImport();
  fixDenoShadowEvidenceShape();
  const seal = rebuildSeal();
  console.log("EVA_ORCHESTRATOR_UNDER10_FINALIZED");
  console.log(`FILES:${seal.fileCount}`);
  console.log(`SEAL:${SEAL_RELATIVE}`);
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exit(1);
}
