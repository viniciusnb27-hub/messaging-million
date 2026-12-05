import fs from "node:fs";
import { spawn } from "node:child_process";
import { loadEdgeFunctionInventory, requiresNoVerifyJwt } from "./lib/edge-function-inventory.mjs";

function arg(name) {
  const i = process.argv.indexOf(name);
  return i >= 0 ? process.argv[i + 1] : undefined;
}

const projectRef = arg("--project-ref");
const manifestPath = arg("--manifest");
if (!projectRef || !manifestPath) {
  throw new Error(
    "Usage: deploy-edge-functions-manifest.mjs --project-ref <ref> --manifest <json>",
  );
}

const manifest = JSON.parse(fs.readFileSync(manifestPath, "utf8"));
if (manifest.externalEffects !== false) throw new Error("NO_GO_EDGE_MANIFEST_EXTERNAL_EFFECTS");
if (manifest.productionMutationAuthorized !== false) {
  throw new Error("NO_GO_EDGE_MANIFEST_MUST_NOT_PREAUTHORIZE_PRODUCTION");
}
if (manifest.applyPolicy?.pruningRemoteFunctionsForbidden !== true) {
  throw new Error("NO_GO_EDGE_MANIFEST_PRUNE_POLICY");
}

const names = [
  ...new Set(Object.values(manifest.domains || {}).flatMap((d) => d.edgeFunctions || [])),
].sort();
if (!names.length) {
  // A release train that declares no Edge Function (migrations and/or the
  // application only) is a no-op here; the train 13 apply failed on this.
  // Any other empty manifest is still a NO_GO.
  const train =
    /^EVA-TREM-/.test(manifest.id ?? "") &&
    Array.isArray(manifest.humanAuthorization?.scope?.edgeFunctions) &&
    manifest.humanAuthorization.scope.edgeFunctions.length === 0;
  if (!train) throw new Error("NO_GO_EDGE_MANIFEST_EMPTY");
  console.log(`EDGE_MANIFEST_TRAIN_WITHOUT_EDGE_FUNCTIONS:${manifest.id}`);
  process.exit(0);
}
const inventory = await loadEdgeFunctionInventory();

for (const name of names) {
  const details = inventory.functions?.[name];
  if (!details) throw new Error(`NO_GO_EDGE_MANIFEST_NOT_IN_INVENTORY:${name}`);
  if (!fs.existsSync(`supabase/functions/${name}/index.ts`)) {
    throw new Error(`NO_GO_EDGE_MANIFEST_SOURCE_MISSING:${name}`);
  }
}

function runSupabase(args) {
  return new Promise((resolve, reject) => {
    const child = spawn("supabase", args, {
      stdio: "inherit",
      shell: process.platform === "win32",
    });
    child.once("error", reject);
    child.once("exit", (code) => {
      if (code === 0) resolve();
      else reject(new Error(`supabase ${args.join(" ")} exited with ${code ?? "unknown"}`));
    });
  });
}

console.log(`EDGE_MANIFEST_FUNCTIONS:${names.join(",")}`);
for (const name of names) {
  const details = inventory.functions[name];
  const args = ["functions", "deploy", name, "--project-ref", projectRef];
  if (requiresNoVerifyJwt(details)) args.push("--no-verify-jwt");
  try {
    await runSupabase(args);
  } catch (error) {
    // The default path bundles with Docker and pulls the edge-runtime image from a public
    // registry whose anonymous pull quota is shared by GitHub runners ("toomanyrequests").
    // Bundling through the Management API deploys the same source without Docker.
    console.warn(`EDGE_DEPLOY_DOCKER_FAILED:${name}:${error.message}; retrying with --use-api`);
    await runSupabase([...args, "--use-api"]);
  }
}
console.log("EDGE_MANIFEST_DEPLOY_PASS");
