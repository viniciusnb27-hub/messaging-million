#!/usr/bin/env node
import fs from "node:fs";
import path from "node:path";

const root = process.cwd();
const req = (p) => {
  const full = path.join(root, p);
  if (!fs.existsSync(full)) throw new Error(`NO_GO_PR156_FINAL_STATIC_MISSING:${p}`);
  return full;
};
const read = (p) => fs.readFileSync(req(p), "utf8");

const authority = "docs/eden/EDEN-EVA-PR156-FINAL-5MIN-EXECUTION-PROMPT-20260819.md";
const machine = "docs/eden/specs/full-eden-under10/pr156-final-5min-execution-20260819.json";
const releaseIndex = "docs/eden/EDEN-EVA-RELEASE-CONTROL-INDEX-20260819.md";
const planes = "docs/eden/EDEN-EVA-RELEASE-PLANES-20260819.md";
const registryPath = "docs/eden/specs/eva-release-activation-registry-20260819.json";
const backendPath = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const closureMap = "docs/eden/specs/full-eden-under10/pr156-proof-ledger-closure-map-20260819.json";
const supplementalPath =
  "docs/eden/specs/full-eden-under10/pr156-final-supplemental-proof-gates-20260820.json";
const financeMaximumSpec =
  "docs/eden/specs/full-eden-under10/financial-maximum-completeness-20260820.json";
const financeMaximumProof =
  "docs/eden/evidence/full-eden-under10/FINANCE-MAXIMUM-COMPLETENESS-PROOF.json";
const financeMaximumValidator =
  "scripts/eden/validate-eva-finance-maximum-completeness-contract.mjs";
const solReconPath = "docs/eden/evidence/PR156-SOL-COORDINATION-RECONCILIATION-20260820.json";
const sealV2 = "scripts/eden/verify-eva-full-eden-under10-seal-v2.mjs";
const prodWorkflow = ".github/workflows/deploy-production.yml";
const ciWorkflow = ".github/workflows/ci.yml";
const manifestEdgeDeployer = "scripts/deploy-edge-functions-manifest.mjs";
const node22Check = "scripts/eden/eva-pr156-node22-runtime-check.sh";
const edgeInventoryBase = "supabase/functions/inventory.json";
const edgeInventoryExt = "supabase/functions/inventory.extensions.json";
const supabaseConfig = "supabase/config.toml";

for (const p of [
  authority,
  machine,
  releaseIndex,
  planes,
  registryPath,
  backendPath,
  closureMap,
  supplementalPath,
  financeMaximumSpec,
  financeMaximumProof,
  financeMaximumValidator,
  solReconPath,
  sealV2,
  prodWorkflow,
  ciWorkflow,
  manifestEdgeDeployer,
  node22Check,
  edgeInventoryBase,
  edgeInventoryExt,
  supabaseConfig,
])
  req(p);

const machineSpec = JSON.parse(read(machine));
const registry = JSON.parse(read(registryPath));
const backend = JSON.parse(read(backendPath));
const closure = JSON.parse(read(closureMap));
const supplemental = JSON.parse(read(supplementalPath));
const solRecon = JSON.parse(read(solReconPath));

if (machineSpec.status !== "FINAL_EXECUTION_AUTHORITY")
  throw new Error("NO_GO_PR156_FINAL_AUTHORITY_STATUS");
if (
  machineSpec.targets?.finalAggregateCertificationHardCeilingSeconds !== 600 ||
  machineSpec.targets?.finalSealAndDriftHardCeilingSeconds !== 300 ||
  machineSpec.targets?.desiredCeilingSeconds !== 1200
)
  throw new Error("NO_GO_PR156_FINAL_TIME_BUDGET_RECONCILIATION");
if (machineSpec.toolchain?.node !== "22.x-real-runtime-required-for-v8-coverage")
  throw new Error("NO_GO_PR156_NODE22_CONTRACT");
if (machineSpec.toolchain?.nodeToBunShimForCoverageAllowed !== false)
  throw new Error("NO_GO_PR156_NODE_BUN_SHIM_CONTRACT");
if (
  machineSpec.agents?.coordinator !== "SOL" ||
  machineSpec.agents?.solIsMandatoryProofLane !== false
)
  throw new Error("NO_GO_PR156_SOL_COORDINATION_MACHINE");
if (
  solRecon.status !== "CANONICAL_RECONCILIATION" ||
  solRecon.rule?.solCoordinatesFinalExecution !== true ||
  solRecon.rule?.solIsMandatoryProofLane !== false ||
  solRecon.rule?.solDeepEscalationIsRequiredForPass !== false ||
  solRecon.rule?.solDeepEscalationDefault !== "DENY" ||
  solRecon.rule?.solDeepEscalationAllowedOnlyFor !==
    "UNRESOLVED_HIGH_RISK_OR_P0_REQUIRING_DEEP_REASONING" ||
  solRecon.rule?.terraAndLunaRemainPrimaryParallelExecutionFamilies !== true
)
  throw new Error("NO_GO_PR156_SOL_COORDINATION_RECONCILIATION");
if (
  machineSpec.supplementalProofGates?.authority !== supplementalPath ||
  machineSpec.supplementalProofGates?.requiredBeforeLedgerClosure !== true
)
  throw new Error("NO_GO_PR156_SUPPLEMENTAL_PROOF_AUTHORITY");
if (
  supplemental.status !== "MANDATORY_BEFORE_LEDGER_CLOSURE" ||
  supplemental.mappingPolicy?.markPassByInferenceFromTopLevelCoverageForbidden !== true
)
  throw new Error("NO_GO_PR156_SUPPLEMENTAL_PROOF_POLICY");

const cheap = machineSpec.cheapPreflight?.commands || [];
for (const cmd of [
  "node scripts/eden/eva-pr156-final-static-preflight.mjs",
  "bash scripts/eden/eva-pr156-node22-runtime-check.sh",
]) {
  if (!cheap.includes(cmd)) throw new Error(`NO_GO_PR156_CHEAP_PREFLIGHT_COMMAND:${cmd}`);
}
if (
  machineSpec.externalEffectsDefault !== false ||
  registry.defaultExternalEffects !== false ||
  backend.externalEffects !== false
)
  throw new Error("NO_GO_PR156_EXTERNAL_EFFECTS_DEFAULT");
if (backend.productionMutationAuthorized !== false)
  throw new Error("NO_GO_PR156_BACKEND_APPLY_PREAUTHORIZED");
if (
  backend.applyPolicy?.providerActivationForbidden !== true ||
  backend.applyPolicy?.schedulerMutationForbidden !== true ||
  backend.applyPolicy?.pruningRemoteFunctionsForbidden !== true
)
  throw new Error("NO_GO_PR156_BACKEND_SAFETY_POLICY");
if (backend.applyPolicy?.includeAllMigrationPushForbidden !== true)
  throw new Error("NO_GO_PR156_INCLUDE_ALL_POLICY");

const migrationDir = req("supabase/migrations");
const migrationFiles = fs.readdirSync(migrationDir).filter((n) => /^\d{14}_.+\.sql$/.test(n));
const forbiddenW0 = new Set(["20260817144041", "20260817144412", "20260817144519"]);
const packagedPrefixes = [];
const packagedFunctions = [];
for (const [domain, spec] of Object.entries(backend.domains || {})) {
  for (const prefix of spec.migrationsPrefix || []) {
    if (forbiddenW0.has(prefix))
      throw new Error(`NO_GO_PR156_W0_MIGRATION_PACKAGED:${domain}:${prefix}`);
    const matches = migrationFiles.filter((n) => n.startsWith(`${prefix}_`));
    if (matches.length !== 1)
      throw new Error(
        `NO_GO_PR156_MIGRATION_PREFIX_RESOLUTION:${domain}:${prefix}:matches=${matches.length}`,
      );
    packagedPrefixes.push(prefix);
  }
  for (const fn of spec.edgeFunctions || []) {
    req(`supabase/functions/${fn}/index.ts`);
    packagedFunctions.push(fn);
  }
}
if (new Set(packagedPrefixes).size !== packagedPrefixes.length)
  throw new Error("NO_GO_PR156_DUPLICATE_PACKAGED_MIGRATION_PREFIX");
if (new Set(packagedFunctions).size !== packagedFunctions.length)
  throw new Error("NO_GO_PR156_DUPLICATE_PACKAGED_EDGE_FUNCTION");

const baseline = backend.productionBaseline?.lastKnownProductionMigration;
if (!/^\d{14}$/.test(String(baseline || "")))
  throw new Error("NO_GO_PR156_PRODUCTION_BASELINE_MIGRATION");
const localPostBaseline = migrationFiles
  .map((n) => n.slice(0, 14))
  .filter((prefix) => prefix > baseline)
  .sort();
const packagedSorted = [...packagedPrefixes].sort();
const missingFromPackage = localPostBaseline.filter((p) => !packagedSorted.includes(p));
const packagedOutsideDelta = packagedSorted.filter((p) => !localPostBaseline.includes(p));
if (missingFromPackage.length || packagedOutsideDelta.length) {
  throw new Error(
    `NO_GO_PR156_BACKEND_DELTA_COVERAGE:missing=${missingFromPackage.join(",") || "none"}:outside=${packagedOutsideDelta.join(",") || "none"}`,
  );
}

const baseInventory = JSON.parse(read(edgeInventoryBase));
const extInventory = JSON.parse(read(edgeInventoryExt));
const edgeInventory = { ...(baseInventory.functions || {}) };
for (const [name, details] of Object.entries(extInventory.functions || {})) {
  if (edgeInventory[name])
    throw new Error(`NO_GO_PR156_DUPLICATE_EDGE_INVENTORY_AUTHORITY:${name}`);
  edgeInventory[name] = details;
}
const configText = read(supabaseConfig);
for (const fn of packagedFunctions) {
  const details = edgeInventory[fn];
  if (!details) throw new Error(`NO_GO_PR156_PACKAGED_EDGE_NOT_IN_INVENTORY:${fn}`);
  const expectedVerify = details.verify_jwt === false ? "false" : "true";
  const blockPattern = new RegExp(
    `\\[functions\\.${fn.replace(/[.*+?^${}()|[\\]\\]/g, "\\$&")}\\]\\s*\\nverify_jwt\\s*=\\s*${expectedVerify}(?:\\s|$)`,
  );
  if (!blockPattern.test(configText))
    throw new Error(`NO_GO_PR156_EDGE_CONFIG_PARITY:${fn}:verify_jwt=${expectedVerify}`);
}

const dockerfile = read("Dockerfile");
const uiDeploy = read("scripts/deploy-production-ui-only-vps.sh");
const rollback = read("scripts/eden/eva-pr156-ui-release-rollback.sh");
for (const token of [
  "ARG VITE_EVA_UI_RELEASE_MODE=off",
  "ENV VITE_EVA_UI_RELEASE_MODE=$VITE_EVA_UI_RELEASE_MODE",
]) {
  if (!dockerfile.includes(token)) throw new Error(`NO_GO_PR156_UI_MODE_DOCKERFILE:${token}`);
}
if (!uiDeploy.includes('--build-arg "VITE_EVA_UI_RELEASE_MODE=visual_only"'))
  throw new Error("NO_GO_PR156_UI_MODE_BUILD_ARG");
if (!uiDeploy.includes("com.yatta.eva.ui_only=true"))
  throw new Error("NO_GO_PR156_UI_RELEASE_LABEL");
for (const token of ["verify_public_release", "NO_GO_UI_ROLLBACK_PUBLIC_VERIFY_FAILED"]) {
  if (!rollback.includes(token)) throw new Error(`NO_GO_PR156_UI_ROLLBACK_VERIFY:${token}`);
}

const prod = read(prodWorkflow);
const ci = read(ciWorkflow);
for (const [name, text] of [
  ["production", prod],
  ["ci", ci],
]) {
  if (text.includes("db push --linked --include-all"))
    throw new Error(`NO_GO_PR156_INCLUDE_ALL_PRESENT:${name}`);
  if (text.includes("supabase db push --linked"))
    throw new Error(`NO_GO_PR156_DIRECT_MIGRATION_PUSH_PRESENT:${name}`);
  if (!text.includes("run-pr156-reconciled-migration-release.sh"))
    throw new Error(`NO_GO_PR156_RECONCILED_MIGRATION_RUNNER_MISSING:${name}`);
  if (!text.includes("deploy-edge-functions-manifest.mjs"))
    throw new Error(`NO_GO_PR156_MANIFEST_EDGE_DEPLOY_MISSING:${name}`);
}
if (!prod.includes("deploy_application:"))
  throw new Error("NO_GO_PR156_PRODUCTION_PLANES_NOT_DECOUPLED");
if (!prod.includes("version: 2.111.0") || !ci.includes("version: 2.111.0"))
  throw new Error("NO_GO_PR156_SUPABASE_CLI_VERSION_DRIFT");

for (const p of Object.values(closure.canonicalLedgers || {})) req(p);
if (!closure.acceptedPrecertificationEvidenceSources?.LOCAL_CONTENT_ADDRESSED)
  throw new Error("NO_GO_PR156_LOCAL_PROVENANCE_CLOSURE_MAP");
for (const token of [
  "FINAL_EXECUTION_AUTHORITY",
  "Node real 22.x",
  "EXTERNAL_EFFECTS=false",
  "SEALED_FULL_EDEN_PREBUILD_CERTIFIED",
]) {
  if (!read(authority).includes(token)) throw new Error(`NO_GO_PR156_FINAL_PROMPT_TOKEN:${token}`);
}
for (const token of ["FRONTEND / UI", "BACKEND SUBSTRATE", "ACTIVATION"]) {
  if (!read(planes).includes(token)) throw new Error(`NO_GO_PR156_RELEASE_PLANES_TOKEN:${token}`);
}

console.log("PR156_FINAL_STATIC_PREFLIGHT_PASS");
console.log(`PRODUCTION_BASELINE_MIGRATION:${baseline}`);
console.log(`BACKEND_MIGRATIONS_PACKAGED:${packagedPrefixes.length}`);
console.log("BACKEND_POST_BASELINE_DELTA:COVERED_100_PERCENT");
console.log(`BACKEND_EDGE_FUNCTIONS_PACKAGED:${packagedFunctions.length}`);
console.log("BACKEND_EDGE_FUNCTIONS:INVENTORY_AND_CONFIG_PARITY");
console.log("UI_ONLY_BUILD_MODE:WIRED");
console.log("UI_ROLLBACK_PUBLIC_VERIFY:WIRED");
console.log("MIGRATION_INCLUDE_ALL:FORBIDDEN");
console.log("EDGE_DEPLOY:MANIFEST_DRIVEN");
console.log("PROOF_LEDGER_PATHS:RESOLVED");
console.log("SUPPLEMENTAL_DETAILED_PROOF:MANDATORY");
console.log("SOL_COORDINATION:RECONCILED");
console.log("NODE22_COVERAGE_CONTRACT:ENFORCED");
console.log("SEAL_V2:PROVENANCE_AND_EVIDENCE_ONLY_DRIFT_ENFORCED");
console.log("EXTERNAL_EFFECTS:false");
