import { PATIENT_PUBLIC_PLANS_API_PATH, configuredPatientHost } from "./patient-host";
import { parsePatientPublicPlans, type PatientPublicPlan } from "./patient-public-plans";

type Env = Record<string, string | undefined>;
type Options = { env?: Env; fetchImpl?: typeof fetch; now?: () => number };

const CACHE_MS = 5 * 60_000;
let cache: { at: number; plans: PatientPublicPlan[] } | null = null;

/** Test hook: the in-memory catalogue cache is per process. */
export function resetPatientPublicPlansCache() {
  cache = null;
}

/** `EVA_PATIENT_PUBLIC_PLANS_NOINDEX=true` asks search engines not to list the page. */
export function patientPublicPlansNoindex(env: Env = process.env): boolean {
  return env.EVA_PATIENT_PUBLIC_PLANS_NOINDEX === "true";
}

/**
 * Public, read-only price list for the page before login. It answers only on
 * the patient Host, only GET, and returns only plan code, price and lives from
 * the approved catalogue. The service key never leaves this server.
 */
export async function createPatientPublicPlansResponse(
  request: Request,
  options: Options = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  const fetchImpl = options.fetchImpl ?? fetch;
  const now = options.now ?? Date.now;
  const url = new URL(request.url);
  const noindex = patientPublicPlansNoindex(env);
  const respond = (body: unknown, status = 200, maxAge = 0) =>
    new Response(JSON.stringify(body), {
      status,
      headers: {
        "content-type": "application/json",
        "cache-control": maxAge > 0 ? `public, max-age=${maxAge}` : "no-store, max-age=0",
        "x-content-type-options": "nosniff",
        "x-robots-tag": "noindex",
      },
    });
  if (
    request.headers.get("host") !== configuredPatientHost(env) ||
    url.pathname !== PATIENT_PUBLIC_PLANS_API_PATH
  )
    return respond({ error: "not_found" }, 404);
  if (request.method !== "GET") return respond({ error: "method_not_allowed" }, 405);
  if (cache && now() - cache.at < CACHE_MS)
    return respond({ plans: cache.plans, noindex }, 200, 300);

  const supabaseUrl = (env.SUPABASE_URL ?? env.VITE_SUPABASE_URL)?.replace(/\/+$/, "");
  const serviceKey = env.EVA_PATIENT_AUTH_SERVICE_KEY ?? env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !serviceKey) return respond({ error: "plans_unavailable", noindex }, 503);
  try {
    const response = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_patient_public_plan_catalog`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: "{}",
      signal: AbortSignal.timeout(5_000),
    });
    if (!response.ok) return respond({ error: "plans_unavailable", noindex }, 503);
    const plans = parsePatientPublicPlans(await response.json());
    cache = { at: now(), plans };
    return respond({ plans, noindex }, 200, 300);
  } catch {
    return respond({ error: "plans_unavailable", noindex }, 503);
  }
}
