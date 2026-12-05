import { configuredPatientHost } from "./patient-host";

export const PATIENT_APPLE_ASSOCIATION_PATH = "/.well-known/apple-app-site-association";
export const PATIENT_ASSET_LINKS_PATH = "/.well-known/assetlinks.json";

/**
 * Paths the MobiMedical app opens as universal / app links. /entrada-clinica and /primeiro-acesso
 * stay on the web: the WhatsApp link carries a signed ?challenge= that opens the limited session
 * of a person without an account, and the app has no way to use it.
 */
export const PATIENT_APP_LINK_PATHS = ["/proposta/*", "/cliente/saude"] as const;

// Package id is public (it is in the store URL), so it has a default; the signing
// fingerprints and the Apple team id come only from the environment.
const DEFAULT_ANDROID_PACKAGE = "br.com.mobimedical.app";
const APPLE_APP_ID = /^[A-Z0-9]{10}\.[A-Za-z0-9.-]{3,155}$/;
const ANDROID_PACKAGE = /^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$/;
const SHA256_FINGERPRINT = /^([0-9A-F]{2}:){31}[0-9A-F]{2}$/;

type Env = Record<string, string | undefined>;

export function isPatientWellKnownPath(pathname: string): boolean {
  return pathname === PATIENT_APPLE_ASSOCIATION_PATH || pathname === PATIENT_ASSET_LINKS_PATH;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json",
      "cache-control": status === 200 ? "public, max-age=3600" : "no-store",
      "x-content-type-options": "nosniff",
    },
  });
}

/**
 * Serves the two verification files for the app links. Content comes from the runtime env
 * (EVA_APPLE_APP_ID, EVA_ANDROID_PACKAGE_NAME, EVA_ANDROID_SHA256_FINGERPRINTS); with a missing
 * or malformed value the file is 404 instead of an empty or wrong association.
 */
export function createPatientWellKnownResponse(request: Request, env: Env = process.env): Response {
  const url = new URL(request.url);
  if (
    request.headers.get("host")?.toLowerCase() !== configuredPatientHost(env) ||
    !isPatientWellKnownPath(url.pathname)
  )
    return json({ error: "not_found" }, 404);
  if (request.method !== "GET" && request.method !== "HEAD")
    return json({ error: "method_not_allowed" }, 405);

  if (url.pathname === PATIENT_APPLE_ASSOCIATION_PATH) {
    const appId = env.EVA_APPLE_APP_ID?.trim() ?? "";
    if (!APPLE_APP_ID.test(appId)) return json({ error: "not_found" }, 404);
    return json({
      applinks: {
        details: [
          {
            appIDs: [appId],
            components: PATIENT_APP_LINK_PATHS.map((path) => ({ "/": path })),
          },
        ],
      },
    });
  }

  const packageName = env.EVA_ANDROID_PACKAGE_NAME?.trim() || DEFAULT_ANDROID_PACKAGE;
  const fingerprints = (env.EVA_ANDROID_SHA256_FINGERPRINTS ?? "")
    .split(",")
    .map((value) => value.trim().toUpperCase())
    .filter(Boolean);
  if (
    !ANDROID_PACKAGE.test(packageName) ||
    fingerprints.length === 0 ||
    !fingerprints.every((value) => SHA256_FINGERPRINT.test(value))
  )
    return json({ error: "not_found" }, 404);
  return json([
    {
      relation: ["delegate_permission/common.handle_all_urls"],
      target: {
        namespace: "android_app",
        package_name: packageName,
        sha256_cert_fingerprints: fingerprints,
      },
    },
  ]);
}
