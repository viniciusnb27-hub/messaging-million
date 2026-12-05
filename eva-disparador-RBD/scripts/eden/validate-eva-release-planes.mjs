#!/usr/bin/env node
import fs from "node:fs";

const registryPath = "docs/eden/specs/eva-release-activation-registry-20260819.json";
const planesPath = "docs/eden/EDEN-EVA-RELEASE-PLANES-20260819.md";

for (const file of [registryPath, planesPath]) {
  if (!fs.existsSync(file)) throw new Error(`NO_GO_RELEASE_PLANES_MISSING:${file}`);
}

const registry = JSON.parse(fs.readFileSync(registryPath, "utf8"));
const allowedStates = new Set([
  "UI_AVAILABLE_BACKEND_PENDING",
  "BACKEND_READY_EFFECTS_OFF",
  "READY_FOR_ACTIVATION",
  "ACTIVE_GOVERNED",
  "SUSPENDED",
  "BLOCKED",
]);

if (registry.status !== "CANONICAL") throw new Error("NO_GO_RELEASE_REGISTRY_NOT_CANONICAL");
if (registry.defaultExternalEffects !== false)
  throw new Error("NO_GO_RELEASE_EXTERNAL_EFFECTS_DEFAULT");
if (registry.productionPolicy?.frontendDeployMayApplyMigrations !== false)
  throw new Error("NO_GO_UI_MIGRATION_SIDE_EFFECT");
if (registry.productionPolicy?.frontendDeployMayDeployEdgeFunctions !== false)
  throw new Error("NO_GO_UI_EDGE_SIDE_EFFECT");
if (registry.productionPolicy?.frontendDeployMayChangeScheduler !== false)
  throw new Error("NO_GO_UI_SCHEDULER_SIDE_EFFECT");
if (registry.productionPolicy?.backendDeployMayAutoActivateProviders !== false)
  throw new Error("NO_GO_BACKEND_AUTO_ACTIVATION");
if (registry.productionPolicy?.activationRequiresExplicitGo !== true)
  throw new Error("NO_GO_ACTIVATION_EXPLICIT_GO_REQUIRED");

for (const [name, module] of Object.entries(registry.modules || {})) {
  if (!allowedStates.has(module.state))
    throw new Error(`NO_GO_RELEASE_MODULE_STATE:${name}:${module.state}`);
  if (
    module.externalEffect === true &&
    !["BLOCKED", "SUSPENDED", "READY_FOR_ACTIVATION", "ACTIVE_GOVERNED"].includes(module.state)
  ) {
    throw new Error(`NO_GO_EXTERNAL_EFFECT_STATE:${name}:${module.state}`);
  }
  if (
    module.state === "ACTIVE_GOVERNED" &&
    module.externalEffect === true &&
    !module.activationGate
  ) {
    throw new Error(`NO_GO_ACTIVE_EXTERNAL_MODULE_WITHOUT_GATE:${name}`);
  }
}

const planes = fs.readFileSync(planesPath, "utf8");
for (const token of [
  "FRONTEND / UI",
  "BACKEND SUBSTRATE",
  "ACTIVATION",
  "EXTERNAL_EFFECTS=false",
]) {
  if (!planes.includes(token)) throw new Error(`NO_GO_RELEASE_PLANES_CONTRACT_TOKEN:${token}`);
}

console.log("EVA_RELEASE_PLANES_CONTRACT_PASS");
console.log("FRONTEND_DEPLOY_INDEPENDENT:true");
console.log("BACKEND_SUBSTRATE_INDEPENDENT:true");
console.log("ACTIVATION_EXPLICIT_GO:true");
console.log("EXTERNAL_EFFECTS:false");
