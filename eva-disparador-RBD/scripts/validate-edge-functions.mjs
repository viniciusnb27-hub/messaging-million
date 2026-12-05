import { readdir, readFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import { resolve } from "node:path";
import {
  isLogicalPublicRoute,
  isHandlerVerifiedUserJwt,
  loadEdgeFunctionInventory,
  requiresNoVerifyJwt,
} from "./lib/edge-function-inventory.mjs";

const root = process.cwd();
const configPath = resolve(root, "supabase/config.toml");
const envPaths = [".env.example", ".env.production.example"].map((path) => resolve(root, path));

const inventory = await loadEdgeFunctionInventory();
const inventoryEntries = Object.entries(inventory.functions ?? {});
const directoryNames = (await readdir(resolve(root, "supabase/functions"), { withFileTypes: true }))
  .filter(
    (entry) =>
      entry.isDirectory() &&
      entry.name !== "_shared" &&
      existsSync(resolve(root, "supabase/functions", entry.name, "index.ts")),
  )
  .map((entry) => entry.name)
  .sort();
const inventoryNames = inventoryEntries.map(([name]) => name).sort();

const missingInventory = directoryNames.filter((name) => !inventoryNames.includes(name));
const staleInventory = inventoryNames.filter((name) => !directoryNames.includes(name));
if (missingInventory.length || staleInventory.length) {
  throw new Error(
    `Edge Function inventory mismatch. Missing: ${missingInventory.join(", ") || "none"}. Stale: ${staleInventory.join(", ") || "none"}.`,
  );
}

for (const [name, details] of inventoryEntries) {
  if (
    !details.auth_mode ||
    !details.caller ||
    !details.secret ||
    !details.callback ||
    !details.test
  ) {
    throw new Error(`Incomplete Edge Function inventory entry: ${name}`);
  }
  if (
    details.verify_jwt === false &&
    details.auth_mode !== "internal_secret" &&
    !isHandlerVerifiedUserJwt(details) &&
    !isLogicalPublicRoute(details)
  ) {
    throw new Error(
      `Edge Function ${name} disables JWT without an approved callback/public/internal auth mode.`,
    );
  }
  if (isHandlerVerifiedUserJwt(details)) {
    const source = await readFile(resolve(root, "supabase/functions", name, "index.ts"), "utf8");
    if (!source.includes("requireUser(request)")) {
      throw new Error(
        `Handler-verified Edge Function ${name} must call requireUser(request) before serving requests.`,
      );
    }
  }
}

const config = await readFile(configPath, "utf8");
const noVerifyJwtFunctions = [
  ...config.matchAll(/^\[functions\.([^\]]+)]\s*\r?\nverify_jwt\s*=\s*false\s*$/gm),
].map((match) => match[1]);

for (const name of noVerifyJwtFunctions) {
  const entry = inventory.functions[name];
  if (!entry || !requiresNoVerifyJwt(entry)) {
    throw new Error(
      `Function ${name} disables JWT without an approved Edge Function inventory policy.`,
    );
  }
}

const expectedNoVerifyJwtFunctions = inventoryEntries
  .filter(([, details]) => requiresNoVerifyJwt(details))
  .map(([name]) => name)
  .sort();
if (
  JSON.stringify([...noVerifyJwtFunctions].sort()) !== JSON.stringify(expectedNoVerifyJwtFunctions)
) {
  throw new Error(
    `verify_jwt=false configuration does not match the approved inventory. Expected: ${expectedNoVerifyJwtFunctions.join(", ") || "none"}; configured: ${[...noVerifyJwtFunctions].sort().join(", ") || "none"}.`,
  );
}

for (const envPath of envPaths) {
  const env = await readFile(envPath, "utf8");
  if (/^EVA_WEBHOOK_AUTH_REQUIRED\s*=\s*false\s*$/m.test(env)) {
    throw new Error(`${envPath} disables mandatory webhook authentication.`);
  }
  if (/^EVA_WEBHOOK_(ALLOW_QUERY_TOKEN|CALLBACK_TOKEN)\s*=/m.test(env)) {
    throw new Error(`${envPath} contains a retired query-token webhook fallback.`);
  }
}

const logicalPublicRoutes = inventoryEntries.filter(([, details]) =>
  isLogicalPublicRoute(details),
).length;
const internalNoJwtRoutes = inventoryEntries.filter(
  ([, details]) => details.auth_mode === "internal_secret" && details.verify_jwt === false,
).length;

console.log(
  `Validated ${directoryNames.length} Edge Functions from ${inventory.sources.length} inventory source(s): ${logicalPublicRoutes} approved public/callback routes and ${internalNoJwtRoutes} internal no-JWT routes.`,
);
