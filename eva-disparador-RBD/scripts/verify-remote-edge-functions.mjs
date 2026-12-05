import { readFile } from "node:fs/promises";
import {
  loadEdgeFunctionInventory,
  loadPendingFirstReleaseFunctions,
  requiresNoVerifyJwt,
} from "./lib/edge-function-inventory.mjs";

const inputPath = process.argv[2];
const allowUnexpected = process.argv.includes("--allow-unexpected");
if (!inputPath) {
  throw new Error("Usage: verify-remote-edge-functions.mjs <functions.json> [--allow-unexpected]");
}

const inventory = await loadEdgeFunctionInventory();
const pendingFirstRelease = await loadPendingFirstReleaseFunctions();
const payload = JSON.parse(await readFile(inputPath, "utf8"));
const functions = Array.isArray(payload) ? payload : payload.functions;
if (!Array.isArray(functions)) throw new Error("Supabase Functions output is not a JSON array.");

const expectedFunctions = Object.keys(inventory.functions).sort();
const remoteFunctions = functions
  .map((fn) => fn.slug ?? fn.name)
  .filter((name) => typeof name === "string")
  .sort();

// Inventoried Functions whose only packaging domain is still a certification candidate have
// never been released; they are reported, not treated as drift, until their first release.
const awaitingFirstRelease = expectedFunctions.filter(
  (name) => !remoteFunctions.includes(name) && pendingFirstRelease.includes(name),
);
const missingFunctions = expectedFunctions.filter(
  (name) => !remoteFunctions.includes(name) && !awaitingFirstRelease.includes(name),
);
const expectedNoVerifyJwt = Object.entries(inventory.functions)
  .filter(([name, details]) => requiresNoVerifyJwt(details) && !awaitingFirstRelease.includes(name))
  .map(([name]) => name)
  .sort();
const unexpectedFunctions = remoteFunctions.filter((name) => !expectedFunctions.includes(name));
if (missingFunctions.length || (!allowUnexpected && unexpectedFunctions.length)) {
  throw new Error(
    `Remote Function inventory mismatch. Missing: ${missingFunctions.join(", ") || "none"}. Unexpected: ${unexpectedFunctions.join(", ") || "none"}.`,
  );
}
const remoteNoVerifyJwt = functions
  .filter((fn) => fn?.verify_jwt === false && expectedFunctions.includes(fn.slug ?? fn.name))
  .map((fn) => fn.slug ?? fn.name)
  .filter((name) => typeof name === "string")
  .sort();

if (JSON.stringify(remoteNoVerifyJwt) !== JSON.stringify(expectedNoVerifyJwt)) {
  throw new Error(
    `Remote verify_jwt=false Functions mismatch. Expected ${expectedNoVerifyJwt.join(", ")}; received ${remoteNoVerifyJwt.join(", ") || "none"}.`,
  );
}

console.log(
  `Remote Function inventory and auth policy verified: ${remoteFunctions.length} Functions, ${remoteNoVerifyJwt.length} no-JWT gateway routes with application-level authentication.`,
);
if (awaitingFirstRelease.length) {
  console.warn(
    `Awaiting first release (inventoried, packaged only by certification candidates): ${awaitingFirstRelease.join(", ")}.`,
  );
}
if (allowUnexpected && unexpectedFunctions.length) {
  console.warn(
    `Preserved ${unexpectedFunctions.length} remote Functions outside this release inventory: ${unexpectedFunctions.join(", ")}.`,
  );
}
