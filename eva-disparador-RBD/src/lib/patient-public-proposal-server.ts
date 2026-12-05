import { configuredPatientHost, PATIENT_PUBLIC_PROPOSAL_API_PATH } from "./patient-host";
import { trustedPatientClientIp } from "./patient-auth-server";
import { parsePatientProposalView } from "./patient-proposal";

type Env = Record<string, string | undefined>;
type Options = { env?: Env; fetchImpl?: typeof fetch; now?: () => number };

// Limite por IP (janela de 1 minuto). Sem cabeçalho de IP confiável, todos dividem a mesma cota
// "desconhecido", como o login do portal: um valor forjado nunca abre uma cota nova.
const WINDOW_MS = 60_000;
const MAX_PER_WINDOW = 30;
const buckets = new Map<string, { start: number; count: number }>();

/** Test hook: the in-memory rate limit is per process. */
export function resetPatientPublicProposalRateLimit() {
  buckets.clear();
}

function allow(key: string, now: number): boolean {
  const bucket = buckets.get(key);
  if (!bucket || now - bucket.start >= WINDOW_MS) {
    if (buckets.size > 5_000) buckets.clear();
    buckets.set(key, { start: now, count: 1 });
    return true;
  }
  bucket.count += 1;
  return bucket.count <= (key === "unknown" ? MAX_PER_WINDOW * 10 : MAX_PER_WINDOW);
}

/**
 * Página pública da proposta (/proposta/:token), antes do login. Só no host do paciente, só
 * POST com o token no corpo (fora da URL de API e dos logs de consulta). Devolve o que o banco
 * deixa ver sem login: primeiro nome, plano, vidas, valores e documentos mascarados. A chave de
 * serviço nunca sai deste servidor.
 */
export async function createPatientPublicProposalResponse(
  request: Request,
  options: Options = {},
): Promise<Response> {
  const env = options.env ?? process.env;
  const fetchImpl = options.fetchImpl ?? fetch;
  const now = options.now ?? Date.now;
  const url = new URL(request.url);
  const respond = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: {
        "content-type": "application/json",
        "cache-control": "no-store, max-age=0",
        "x-content-type-options": "nosniff",
        "x-robots-tag": "noindex",
        "referrer-policy": "no-referrer",
      },
    });
  if (
    request.headers.get("host") !== configuredPatientHost(env) ||
    url.pathname !== PATIENT_PUBLIC_PROPOSAL_API_PATH
  )
    return respond({ error: "not_found" }, 404);
  if (request.method !== "POST") return respond({ error: "method_not_allowed" }, 405);
  if (!allow(trustedPatientClientIp(request, env as NodeJS.ProcessEnv) ?? "unknown", now()))
    return respond({ error: "rate_limited" }, 429);

  let token: unknown = null;
  try {
    const text = await request.text();
    if (text.length > 512) return respond({ error: "invalid_request" }, 400);
    token = (JSON.parse(text) as { token?: unknown })?.token;
  } catch {
    return respond({ error: "invalid_request" }, 400);
  }
  if (typeof token !== "string" || !/^[A-Za-z0-9_-]{43}$/.test(token))
    return respond({ state: "NOT_FOUND" }, 404);

  const supabaseUrl = (env.SUPABASE_URL ?? env.VITE_SUPABASE_URL)?.replace(/\/+$/, "");
  const serviceKey = env.EVA_PATIENT_AUTH_SERVICE_KEY ?? env.SUPABASE_SERVICE_ROLE_KEY;
  if (!supabaseUrl || !serviceKey) return respond({ error: "proposal_unavailable" }, 503);
  try {
    const response = await fetchImpl(`${supabaseUrl}/rest/v1/rpc/eva_sales_proposal_link_view`, {
      method: "POST",
      headers: {
        apikey: serviceKey,
        authorization: `Bearer ${serviceKey}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({ p_token: token }),
      signal: AbortSignal.timeout(8_000),
    });
    if (!response.ok) return respond({ error: "proposal_unavailable" }, 503);
    const view = parsePatientProposalView(await response.json());
    if (!view) return respond({ error: "proposal_unavailable" }, 503);
    return respond(view, view.state === "NOT_FOUND" ? 404 : 200);
  } catch {
    return respond({ error: "proposal_unavailable" }, 503);
  }
}
