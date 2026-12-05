import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  createUserClient,
  errorResponse,
  fetchWithTimeout,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalOrServiceRoleRequest,
  requirePost,
  requireUser,
} from "../_shared/request-security.ts";
import {
  buildAuthUrl,
  discoverSingleLocation,
  exchangeCode,
  GoogleBusinessError,
  pullReviews,
  pushProfile,
  refreshAccessToken,
  replyToReview,
  type Fetcher,
  type OAuthClient,
  type SyncTarget,
} from "../_shared/google-business.ts";

// MobiPedidos x Google Business Profile (flag de banco mobipedidos.google_business, padrão OFF).
//   POST {action:"connect_url", restaurant_id}  JWT do dono/admin da loja: registra o state do usuário e devolve a URL do Google
//   POST {action:"callback", code, state}       JWT do MESMO usuário: guarda o refresh token no Vault da loja
//   POST (sem action)                           tick: só o agendador (x-eva-scheduler-secret) ou service role
// Credenciais OAuth (secrets da Function, configuradas pelo dono depois): GOOGLE_BUSINESS_CLIENT_ID,
// GOOGLE_BUSINESS_CLIENT_SECRET e, opcional, GOOGLE_BUSINESS_REDIRECT_URI. Sem elas: 503 fixo.
// Nunca loga token, corpo do Google nem texto de avaliação: só código fixo.
const TIMEOUT_MS = 15_000;
const fetcher: Fetcher = (url, init) => fetchWithTimeout(url, init, TIMEOUT_MS);

function oauthClient(): OAuthClient {
  const clientId = Deno.env.get("GOOGLE_BUSINESS_CLIENT_ID")?.trim();
  const clientSecret = Deno.env.get("GOOGLE_BUSINESS_CLIENT_SECRET")?.trim();
  if (!clientId || !clientSecret)
    throw new HttpError(503, "google_credentials_missing", "Integração ainda não configurada.");
  const redirectUri =
    Deno.env.get("GOOGLE_BUSINESS_REDIRECT_URI")?.trim() ||
    "https://crm.yattatecnologia.com/admin/integracoes";
  return { clientId, clientSecret, redirectUri };
}

const errorCode = (error: unknown) =>
  error instanceof GoogleBusinessError
    ? error.code
    : error instanceof HttpError
      ? error.code
      : "unexpected_error";

const sha256Hex = async (value: string) =>
  Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value))))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");

const randomHex = (bytes: number) =>
  Array.from(crypto.getRandomValues(new Uint8Array(bytes)), (b) =>
    b.toString(16).padStart(2, "0"),
  ).join("");

// O state é gerado aqui, registrado para o usuário autenticado que pediu (RPC com o JWT dele: só dono ou
// admin da loja passa) e devolvido na URL do Google. Quem consente pode ser qualquer pessoa, mas o retorno
// só vale para o mesmo usuário (handleCallback confere o JWT), então repassar o link não grava token alheio.
async function handleConnectUrl(
  request: Request,
  body: Record<string, unknown>,
): Promise<Response> {
  await requireUser(request);
  const restaurantId = typeof body.restaurant_id === "string" ? body.restaurant_id : "";
  if (!/^[0-9a-f-]{36}$/.test(restaurantId))
    throw new HttpError(400, "invalid_restaurant", "Loja inválida.");
  const client = oauthClient();
  const state = randomHex(32);
  const { error } = await createUserClient(request).rpc("eva_mobipedidos_google_connect_begin", {
    p_restaurant_id: restaurantId,
    p_state_hash: await sha256Hex(state),
  });
  if (error)
    throw new HttpError(403, "connect_not_allowed", "Sem permissão para conectar esta loja.");
  return jsonResponse(request, 200, { url: buildAuthUrl(client, state) });
}

// Retorno do Google: a tela do portal repassa code e state com o JWT do usuário logado.
async function handleCallback(request: Request, body: Record<string, unknown>): Promise<Response> {
  const user = await requireUser(request);
  const state = typeof body.state === "string" ? body.state : "";
  const code = typeof body.code === "string" ? body.code : "";
  if (!/^[0-9a-f]{64}$/.test(state) || !code)
    throw new HttpError(400, "invalid_state", "Pedido inválido.");
  const service = createServiceClient();
  const { data, error } = await service.schema("pedidos").rpc("mobipedidos_google_oauth_consume", {
    p_state_hash: await sha256Hex(state),
    p_user_id: user.id,
  });
  if (error || !data?.restaurant_id)
    throw new HttpError(
      400,
      "invalid_state",
      "Pedido expirado ou de outro usuário. Conecte de novo.",
    );
  try {
    const tokens = await exchangeCode(fetcher, oauthClient(), code);
    let found: { account: string | null; location: string | null } = {
      account: null,
      location: null,
    };
    try {
      found = await discoverSingleLocation(fetcher, tokens.accessToken);
    } catch (e) {
      logEvent("google_business_discover_failed", { level: "warn", reason_code: errorCode(e) });
    }
    const { error: storeError } = await service
      .schema("pedidos")
      .rpc("mobipedidos_google_store_connection", {
        p_restaurant_id: data.restaurant_id,
        p_refresh_token: tokens.refreshToken,
        p_account: found.account,
        p_location: found.location,
      });
    if (storeError) throw new HttpError(503, "store_connection_failed", "Indisponível.");
    return jsonResponse(request, 200, { ok: true, location_found: Boolean(found.location) });
  } catch (e) {
    logEvent("google_business_callback_failed", { level: "error", reason_code: errorCode(e) });
    throw e instanceof HttpError
      ? e
      : new HttpError(502, "google_exchange_failed", "O Google recusou a conexão.");
  }
}

async function tick(): Promise<Record<string, unknown>> {
  const service = createServiceClient();
  const rpc = (name: string, args: Record<string, unknown> = {}) =>
    service.schema("pedidos").rpc(name, args);
  const { data: targetsData, error } = await rpc("mobipedidos_google_sync_targets");
  if (error) {
    // Flag desligada (MP-GOOGLE-503-DISABLED) cai aqui: não é falha, só não há o que fazer.
    return { enabled: false };
  }
  const targets = (targetsData ?? []) as SyncTarget[];
  const client = oauthClient();
  const tokens = new Map<string, string>();
  const accessFor = async (restaurantId: string) => {
    const cached = tokens.get(restaurantId);
    if (cached) return cached;
    const { data, error: tokenError } = await rpc("mobipedidos_google_get_refresh_token", {
      p_restaurant_id: restaurantId,
    });
    if (tokenError || !data) throw new GoogleBusinessError("token_missing");
    const access = await refreshAccessToken(fetcher, client, String(data));
    tokens.set(restaurantId, access);
    return access;
  };

  const results: Record<string, string> = {};
  for (const target of targets) {
    let code: string | null = null;
    let pulled = false;
    try {
      const access = await accessFor(target.restaurant_id);
      await pushProfile(fetcher, access, target);
      if (target.google_account_name) {
        const reviews = await pullReviews(
          fetcher,
          access,
          target.google_account_name,
          target.google_location_name,
        );
        if (reviews.length > 0)
          await rpc("mobipedidos_google_upsert_reviews", {
            p_restaurant_id: target.restaurant_id,
            p_reviews: reviews,
          });
        pulled = true;
      }
    } catch (e) {
      code = errorCode(e);
      logEvent("google_business_sync_failed", {
        level: "warn",
        restaurant_id: target.restaurant_id,
        reason_code: code,
      });
    }
    await rpc("mobipedidos_google_record_sync", {
      p_restaurant_id: target.restaurant_id,
      p_ok: code === null,
      p_code: code,
      p_reviews_pulled: pulled,
    });
    results[target.restaurant_id] = code ?? "ok";
  }

  // Respostas pendentes do painel, depois da leitura (assim não colide com a leitura da mesma avaliação).
  const byRestaurant = new Map(targets.map((t) => [t.restaurant_id, t]));
  const { data: claimed } = await rpc("mobipedidos_google_claim_replies", { p_limit: 20 });
  let replied = 0;
  for (const item of (claimed ?? []) as {
    review_id: string;
    restaurant_id: string;
    external_review_id: string;
    reply_text: string;
  }[]) {
    const target = byRestaurant.get(item.restaurant_id);
    let code: string | null = null;
    try {
      if (!target?.google_account_name) throw new GoogleBusinessError("location_missing");
      const access = await accessFor(item.restaurant_id);
      await replyToReview(
        fetcher,
        access,
        target.google_account_name,
        target.google_location_name,
        item.external_review_id,
        item.reply_text,
      );
      replied += 1;
    } catch (e) {
      code = errorCode(e);
      logEvent("google_business_reply_failed", { level: "warn", reason_code: code });
    }
    await rpc("mobipedidos_google_finish_reply", {
      p_review_id: item.review_id,
      p_ok: code === null,
      p_code: code,
    });
  }
  return { enabled: true, stores: targets.length, replied, results };
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const body = (await request.json().catch(() => ({}))) as Record<string, unknown>;
    // Ações do usuário do portal (JWT dele) ou o tick do agendador (segredo interno).
    if (body.action === "connect_url") return await handleConnectUrl(request, body);
    if (body.action === "callback") return await handleCallback(request, body);
    await requireInternalOrServiceRoleRequest(request);
    return jsonResponse(request, 200, await tick());
  } catch (error) {
    return errorResponse(request, error);
  }
});
