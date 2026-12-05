import { readFile } from "node:fs/promises";
import { existsSync } from "node:fs";

const BASE_INVENTORY_PATH = "supabase/functions/inventory.json";
const EXTENSION_INVENTORY_PATH = "supabase/functions/inventory.extensions.json";

export async function loadEdgeFunctionInventory() {
  const base = JSON.parse(await readFile(BASE_INVENTORY_PATH, "utf8"));
  const functions = { ...(base.functions ?? {}) };
  const sources = [BASE_INVENTORY_PATH];

  if (existsSync(EXTENSION_INVENTORY_PATH)) {
    const extension = JSON.parse(await readFile(EXTENSION_INVENTORY_PATH, "utf8"));
    for (const [name, details] of Object.entries(extension.functions ?? {})) {
      if (functions[name]) {
        throw new Error(`Duplicate Edge Function inventory authority: ${name}`);
      }
      functions[name] = details;
    }
    sources.push(EXTENSION_INVENTORY_PATH);
  }

  return {
    version: Math.max(Number(base.version ?? 1), 1),
    functions,
    sources,
  };
}

export function requiresNoVerifyJwt(details) {
  const publicOrCallbackModes = new Set([
    "provider_device_token",
    "share_token",
    "unsubscribe_token",
    "resend_svix_signature",
    "svix_signature",
    "meta_hub_signature",
    "hmac_timestamp",
    "server_signed_challenge",
    "strict_origin_signed_challenge",
    "bridge_key",
    "cpf_password",
    "neutral_identifier_lookup",
    "purpose_bound_otp",
    "signed_challenge_purpose_bound_otp",
    "public_storefront_rate_limited",
    "public_lead_form_rate_limited",
    "meta_hub_signature",
  ]);
  return publicOrCallbackModes.has(details?.auth_mode) || details?.verify_jwt === false;
}

export function isLogicalPublicRoute(details) {
  const publicModes = new Set([
    "provider_device_token",
    "share_token",
    "unsubscribe_token",
    "resend_svix_signature",
    "svix_signature",
    "meta_hub_signature",
    "hmac_timestamp",
    "server_signed_challenge",
    "strict_origin_signed_challenge",
    "bridge_key",
    "cpf_password",
    "neutral_identifier_lookup",
    "purpose_bound_otp",
    "signed_challenge_purpose_bound_otp",
    "public_storefront_rate_limited",
    "public_lead_form_rate_limited",
    "meta_hub_signature",
  ]);
  return publicModes.has(details?.auth_mode);
}

export function isHandlerVerifiedUserJwt(details) {
  return details?.auth_mode === "handler_verified_user_jwt" && details?.verify_jwt === false;
}

const PACKAGE_PATH = "docs/eden/specs/eva-pr156-backend-substrate-package-20260819.json";
const FIRST_RELEASE_PENDING_STATE = "CANDIDATE_REQUIRES_CERTIFICATION";

// A Function that exists in the inventory but whose every packaging domain is still a
// certification candidate has never had a release path to production. Until that domain's
// first exact-main release, its absence remote is expected, not drift.
export function pendingFirstReleaseFunctions(packageDoc) {
  const domains = packageDoc?.domains ?? {};
  const states = new Map();
  for (const domain of Object.values(domains)) {
    for (const name of domain?.edgeFunctions ?? []) {
      const list = states.get(name) ?? [];
      list.push(domain?.state);
      states.set(name, list);
    }
  }
  return [...states.entries()]
    .filter(([, list]) => list.every((state) => state === FIRST_RELEASE_PENDING_STATE))
    .map(([name]) => name)
    .sort();
}

export async function loadPendingFirstReleaseFunctions() {
  if (!existsSync(PACKAGE_PATH)) return [];
  return pendingFirstReleaseFunctions(JSON.parse(await readFile(PACKAGE_PATH, "utf8")));
}
