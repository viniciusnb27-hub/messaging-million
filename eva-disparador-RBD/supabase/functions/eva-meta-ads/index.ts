import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  consumeUserRateLimit,
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireInternalRequest,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  createMetaAdsProvider,
  dateWindow,
  MetaAdsError,
  type MetaAdsProvider,
  normalizeAccountId,
} from "../_shared/providers/meta-ads.ts";
import { ADS_CREDENTIAL_NAMES, adsEnv } from "../_shared/ads-credentials.ts";

// Campanhas do Facebook e do Instagram (Meta Marketing API), flag eva.meta_ads (padrão OFF).
// - Agendador (x-eva-internal-secret, corpo vazio): leitura diária de toda empresa com a flag.
// - Tela (JWT do usuário): "connect" (Diretoria) lista contas/páginas/Instagram; "sync"
//   (gestor) lê sob demanda; "execute" (Diretoria) aplica um pedido já registrado por
//   eva_meta_ads_action_request, dentro do limite de orçamento, e grava quem confirmou.
// Token: o salvo em Integrações → Anúncios (Vault) ou, sem ele, a env META_ADS_ACCESS_TOKEN
// (opcionais META_ADS_APP_SECRET, META_GRAPH_VERSION).
const userBody = z.discriminatedUnion("op", [
  z.object({ op: z.literal("connect"), empresa_id: z.string().uuid() }).strict(),
  z.object({ op: z.literal("sync"), empresa_id: z.string().uuid() }).strict(),
  z.object({ op: z.literal("execute"), action_id: z.string().uuid() }).strict(),
]);
const internalBody = z.object({ empresa_id: z.string().uuid().optional() }).strict();

type Service = ReturnType<typeof createServiceClient>;
const MAX_ACCOUNTS = 5;

async function metaProvider(empresaId: string | null): Promise<MetaAdsProvider> {
  const { env } = await adsEnv({ empresaId, names: ADS_CREDENTIAL_NAMES.meta_ads });
  return createMetaAdsProvider({ env });
}

async function ingest(service: Service, empresaId: string, payload: Record<string, unknown>) {
  const { data, error } = await service.rpc("eva_meta_ads_ingest", {
    p_empresa_id: empresaId,
    p_payload: payload,
  });
  if (error) throw new MetaAdsError("ingest_failed", 503);
  return data as Record<string, unknown>;
}

async function config(service: Service, empresaId: string) {
  const { data, error } = await service.rpc("eva_meta_ads_config", { p_empresa_id: empresaId });
  if (error) throw new HttpError(503, "meta_ads_config_unavailable", "Indisponível.");
  return (data ?? { enabled: false }) as {
    enabled: boolean;
    settings?: { ad_account_ids?: string[]; days_back?: number };
    known_ad_accounts?: string[];
  };
}

async function connect(service: Service, empresaId: string) {
  const assets = await (await metaProvider(empresaId)).listAssets();
  await ingest(service, empresaId, { assets });
  return assets;
}

async function sync(service: Service, empresaId: string) {
  const cfg = await config(service, empresaId);
  if (!cfg.enabled) return { enabled: false };
  let accounts = cfg.settings?.ad_account_ids?.length
    ? cfg.settings.ad_account_ids
    : (cfg.known_ad_accounts ?? []);
  if (!accounts.length)
    accounts = (await connect(service, empresaId))
      .filter((a) => a.kind === "ad_account")
      .map((a) => a.id);
  const { since, until } = dateWindow(new Date(), Number(cfg.settings?.days_back ?? 3));
  const meta = await metaProvider(empresaId);
  const result: Record<string, unknown> = {};
  for (const raw of accounts.slice(0, MAX_ACCOUNTS)) {
    const account = normalizeAccountId(raw);
    try {
      const objects = await meta.listObjects(account);
      const insights = [
        ...(await meta.listInsights(account, "campaign", since, until)),
        ...(await meta.listInsights(account, "adset", since, until)),
        ...(await meta.listInsights(account, "ad", since, until)),
      ];
      result[account] = await ingest(service, empresaId, { objects, insights });
    } catch (error) {
      const code = error instanceof MetaAdsError ? error.code : "unexpected_error";
      logEvent("meta_ads_sync_failed", {
        level: "error",
        empresa_id: empresaId,
        reason_code: code,
      });
      result[account] = `error:${code}`;
    }
  }
  return { enabled: true, since, until, accounts: result };
}

async function execute(service: Service, actionId: string, userId: string) {
  const { data: claim, error } = await service.rpc("eva_meta_ads_action_claim", {
    p_action_id: actionId,
    p_user_id: userId,
  });
  if (error) {
    const code = /meta_ads_[a-z_]+/.exec(error.message ?? "")?.[0] ?? "meta_ads_claim_failed";
    throw new HttpError(
      code === "meta_ads_diretoria_required" ? 403 : 409,
      code,
      "Ação não autorizada.",
    );
  }
  if (!claim?.claimed) return { result: "expired", code: claim?.code ?? "meta_ads_action_expired" };
  const finish = async (
    ok: boolean,
    code: string | null,
    status?: string | null,
    cents?: number | null,
  ) => {
    const { error: finishError } = await service.rpc("eva_meta_ads_action_finish", {
      p_action_id: actionId,
      p_ok: ok,
      p_error_code: code,
      p_status: status ?? null,
      p_daily_budget_cents: cents ?? null,
    });
    if (finishError) logEvent("meta_ads_finish_failed", { level: "error", action_id: actionId });
  };
  try {
    const control =
      claim.action === "set_daily_budget"
        ? { action: "set_daily_budget" as const, cents: Number(claim.to_budget_cents) }
        : { action: claim.action as "pause" | "activate" };
    const provider = await metaProvider(claim.empresa_id ? String(claim.empresa_id) : null);
    const back = await provider.applyControl(String(claim.object_id), control);
    await finish(true, null, back.status, back.dailyBudgetCents);
    return { ...back, result: "done" };
  } catch (err) {
    const code = err instanceof MetaAdsError ? err.code : "unexpected_error";
    logEvent("meta_ads_action_failed", { level: "error", action_id: actionId, reason_code: code });
    await finish(false, code);
    return { result: "failed", code };
  }
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const service = createServiceClient();

    if (request.headers.has("x-eva-internal-secret")) {
      await requireInternalRequest(request);
      const text = await request.text();
      const body = internalBody.parse(text.trim() ? JSON.parse(text) : {});
      let empresas: string[] = body.empresa_id ? [body.empresa_id] : [];
      if (!body.empresa_id) {
        const { data, error } = await service.rpc("eva_meta_ads_enabled_empresas");
        if (error) throw new HttpError(503, "meta_ads_config_unavailable", "Indisponível.");
        empresas = ((data ?? []) as unknown[]).map(String);
      }
      const results: Record<string, unknown> = {};
      for (const empresaId of empresas) results[empresaId] = await sync(service, empresaId);
      return jsonResponse(request, 200, { results });
    }

    const user = await requireUser(request);
    const body = await readValidatedJson(request, userBody);
    await consumeUserRateLimit(service, user.id, "eva-meta-ads", 20, 600);
    if (body.op === "execute")
      return jsonResponse(request, 200, await execute(service, body.action_id, user.id));

    const { data: access, error } = await createUserClient(request).rpc("eva_meta_ads_access", {
      p_empresa_id: body.empresa_id,
    });
    if (error) throw new HttpError(503, "meta_ads_access_unavailable", "Indisponível.");
    if (!access?.enabled)
      throw new HttpError(409, "meta_ads_disabled", "A integração com a Meta está desligada.");
    if (body.op === "connect") {
      if (!access.diretoria)
        throw new HttpError(403, "meta_ads_diretoria_required", "Só a Diretoria conecta a conta.");
      const assets = await connect(service, body.empresa_id);
      return jsonResponse(request, 200, { assets });
    }
    if (!access.manager) throw new HttpError(403, "forbidden", "Acesso negado.");
    return jsonResponse(request, 200, await sync(service, body.empresa_id));
  } catch (error) {
    // 424: a Meta recusou; o código (ex.: meta_token_invalid) chega à tela, que explica.
    if (error instanceof MetaAdsError)
      return errorResponse(
        request,
        new HttpError(
          error.status === 502 ? 424 : error.status,
          error.code,
          "Falha ao falar com a Meta.",
        ),
      );
    if (error instanceof z.ZodError)
      return errorResponse(request, new HttpError(400, "invalid_body", "Pedido inválido."));
    if (error instanceof SyntaxError)
      return errorResponse(request, new HttpError(400, "invalid_body", "Pedido inválido."));
    return errorResponse(request, error);
  }
});
