import { createHash } from "node:crypto";
import { AFFINITY_PRODUCTS } from "./affinity-products";
import {
  fetchLeadDataContactsPage,
  isLeadDataCampaignAudienceEnabled,
  markLeadBaseOffered,
  type LeadDataContactsPage,
} from "./server-runtime";

/**
 * S4: transforma um segmento da Base de Leads (Cofre) em contatos de uma campanha em
 * rascunho. SÓ entra quem tem WhatsApp confirmado (P1 iFood ativo na Receita, depois P2 MEI): o Cofre
 * só entrega esses, o servidor confere de novo e o banco recusa linha sem a confirmação. Só servidor. A decisão do que entra é do banco (eva_campaign_import_leads_batch):
 * opt-out, supressão, clientes, cancelados, repetidos e celular válido. Aqui só se busca no
 * Cofre, em páginas, e se entrega à RPC com o token da própria pessoa (Diretoria).
 */

export const MEI_AUDIENCE_MAX_QUANTITY = 1000;
export const MEI_AUDIENCE_MAX_PAGES = 15;
const BATCH_SIZE = 200;
const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i;

export const CAMPAIGN_SEGMENTS = ["mei", "b2b", "restaurante"] as const;
export type CampaignSegmento = (typeof CAMPAIGN_SEGMENTS)[number];

/**
 * Regra do segmento (contrato campanha-segmentos): restaurante = tem iFood (MEI ou empresa);
 * mei = MEI sem iFood; b2b = empresa sem iFood. O servidor deriva os filtros; o navegador só
 * diz o segmento.
 */
export function segmentFilters(segmento: CampaignSegmento): {
  personType?: "mei" | "empresa";
  ifood: boolean;
} {
  if (segmento === "restaurante") return { ifood: true };
  return { personType: segmento === "mei" ? "mei" : "empresa", ifood: false };
}

export type MeiAudienceFilters = {
  uf: string;
  city: string;
  cnae: string;
  personType?: "mei" | "empresa";
  /** true = só quem tem iFood; false = só quem não tem. */
  ifood?: boolean;
  /** Segmento da campanha; gravado em blast_contacts.segmento pela RPC. Não vai ao Cofre. */
  segmento?: CampaignSegmento;
};
export type MeiAudienceRequest = {
  campaignId: string;
  runKey: string;
  quantity: number;
  filters: MeiAudienceFilters;
  /** Produto da campanha: a fila ordena pela nota de afinidade dele (sem produto, MobiMedical). */
  product?: string;
  /** Fila montada do piloto (por exemplo, Curitiba e Porto Alegre): só quem está nela entra. */
  pilot?: string;
  /**
   * 'on_send': importa também quem ainda não foi checado; o chip checa o WhatsApp no envio
   * (adendo 09/11). Só junto com segmento. Pede 2x a quantidade, porque parte não terá WhatsApp.
   */
  whatsappCheck?: "on_send";
};

export type MeiAudienceResult = {
  campaignId: string;
  inserted: number;
  received: number;
  excluded: Record<string, number>;
  total: number;
  pages: number;
  /** true quando chegou na quantidade pedida ou acabaram os contatos do segmento. */
  done: boolean;
  exhausted: boolean;
};

export class MeiAudienceError extends Error {
  constructor(
    readonly code: string,
    readonly status: number,
  ) {
    super(code);
  }
}

export function parseMeiAudienceRequest(value: unknown): MeiAudienceRequest | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null;
  const v = value as Record<string, unknown>;
  const f = (v.filters ?? {}) as Record<string, unknown>;
  if (typeof v.campaignId !== "string" || !uuid.test(v.campaignId)) return null;
  if (typeof v.runKey !== "string" || !/^[A-Za-z0-9_-]{8,64}$/.test(v.runKey)) return null;
  const quantity = Math.trunc(Number(v.quantity));
  if (!Number.isFinite(quantity) || quantity < 1 || quantity > MEI_AUDIENCE_MAX_QUANTITY)
    return null;
  const uf = typeof f.uf === "string" ? f.uf.trim().toUpperCase() : "";
  const city = typeof f.city === "string" ? f.city.trim() : "";
  const cnae = typeof f.cnae === "string" ? f.cnae.replace(/\D/g, "") : "";
  if ((uf && !/^[A-Z]{2}$/.test(uf)) || city.length > 80 || cnae.length > 10) return null;
  const rawType = typeof f.personType === "string" ? f.personType.trim().toLowerCase() : "";
  if (rawType && rawType !== "mei" && rawType !== "empresa") return null;
  let personType: "mei" | "empresa" | undefined =
    rawType === "mei" || rawType === "empresa" ? rawType : undefined;
  let ifood: boolean | undefined;
  if (f.ifood != null && f.ifood !== "") {
    if (f.ifood === true || f.ifood === "true") ifood = true;
    else if (f.ifood === false || f.ifood === "false") ifood = false;
    else return null;
  }
  const rawSeg = (v.segmento ?? f.segmento) as unknown;
  let segmento: CampaignSegmento | undefined;
  if (rawSeg != null && rawSeg !== "") {
    const s = typeof rawSeg === "string" ? rawSeg.trim().toLowerCase() : "";
    if (!(CAMPAIGN_SEGMENTS as readonly string[]).includes(s)) return null;
    segmento = s as CampaignSegmento;
    // O segmento manda: ignora personType/ifood vindos do navegador.
    const derived = segmentFilters(segmento);
    personType = derived.personType;
    ifood = derived.ifood;
  }
  const product = typeof v.product === "string" ? v.product.trim().toLowerCase() : "";
  if (product && !AFFINITY_PRODUCTS.includes(product)) return null;
  let whatsappCheck: "on_send" | undefined;
  if (v.whatsappCheck != null && v.whatsappCheck !== "") {
    if (v.whatsappCheck !== "on_send" || !segmento) return null;
    whatsappCheck = "on_send";
  }
  const pilot = typeof v.pilot === "string" ? v.pilot.trim().toLowerCase() : "";
  if (pilot && !/^[a-z0-9_]{2,40}$/.test(pilot)) return null;
  return {
    campaignId: v.campaignId,
    runKey: v.runKey,
    quantity,
    filters: {
      uf,
      city,
      cnae,
      ...(personType ? { personType } : {}),
      ...(ifood !== undefined ? { ifood } : {}),
      ...(segmento ? { segmento } : {}),
    },
    ...(product ? { product } : {}),
    ...(pilot ? { pilot } : {}),
    ...(whatsappCheck ? { whatsappCheck } : {}),
  };
}

/** Filtros fixos do público: ativo na Receita e WhatsApp confirmado (P1 e P2, nessa ordem). */
export function nodeFiltersFor(
  filters: MeiAudienceFilters,
  product?: string,
  pilot?: string,
  whatsappCheck?: "on_send",
): Record<string, string | boolean> {
  return {
    source: "ALL",
    activeOnly: true,
    phone: whatsappCheck === "on_send" ? "CHECK_ON_SEND" : "WHATSAPP_CONFIRMED",
    ...(whatsappCheck === "on_send" && filters.segmento ? { segmento: filters.segmento } : {}),
    ...(product ? { product } : {}),
    ...(pilot ? { pilot } : {}),
    ...(filters.uf ? { uf: filters.uf } : {}),
    ...(filters.city ? { city: filters.city } : {}),
    ...(filters.cnae ? { cnae: filters.cnae } : {}),
    ...(filters.personType ? { personType: filters.personType } : {}),
    ...(filters.ifood !== undefined ? { ifood: filters.ifood } : {}),
  };
}

/** Mesmo lote, mesma chave: refazer o pedido não duplica nada. */
export function batchKeyFor(req: MeiAudienceRequest, cursor: string | null): string {
  const digest = createHash("sha256")
    .update(JSON.stringify([req.campaignId, req.runKey, req.filters, cursor ?? ""]))
    .digest("hex");
  return `mei-${digest.slice(0, 40)}`;
}

type RpcCaller = (fn: string, args: Record<string, unknown>) => Promise<unknown>;
type Deps = {
  env?: NodeJS.ProcessEnv;
  fetchImpl?: typeof fetch;
  fetchContacts?: typeof fetchLeadDataContactsPage;
  markOffered?: typeof markLeadBaseOffered;
  now?: () => number;
  budgetMs?: number;
};

function rpcFor(request: Request, env: NodeJS.ProcessEnv, fetchImpl: typeof fetch): RpcCaller {
  const authorization = request.headers.get("authorization")?.trim() ?? "";
  const base = env.SUPABASE_URL?.trim().replace(/\/+$/, "");
  const key =
    env.SUPABASE_PUBLISHABLE_KEY?.trim() ||
    env.SUPABASE_ANON_KEY?.trim() ||
    env.VITE_SUPABASE_PUBLISHABLE_KEY?.trim();
  if (!authorization.startsWith("Bearer ") || !base || !key)
    throw new MeiAudienceError("unauthorized", 401);
  return async (fn, args) => {
    const response = await fetchImpl(`${base}/rest/v1/rpc/${fn}`, {
      method: "POST",
      headers: { apikey: key, Authorization: authorization, "content-type": "application/json" },
      body: JSON.stringify(args),
    });
    const body = (await response.json().catch(() => null)) as
      | { message?: string; code?: string }
      | unknown;
    if (!response.ok) {
      const message = String((body as { message?: string } | null)?.message ?? "");
      if (/director_required|not_found/.test(message)) throw new MeiAudienceError("forbidden", 403);
      if (/not_draft|already_sent/.test(message))
        throw new MeiAudienceError("campaign_not_draft", 409);
      throw new MeiAudienceError("campaign_rpc_failed", 502);
    }
    return body;
  };
}

export function meiAudienceStatus(env: NodeJS.ProcessEnv = process.env) {
  return { enabled: isLeadDataCampaignAudienceEnabled(env) };
}

export async function importMeiAudience(
  request: Request,
  input: MeiAudienceRequest,
  deps: Deps = {},
): Promise<MeiAudienceResult> {
  const env = deps.env ?? process.env;
  const fetchImpl = deps.fetchImpl ?? fetch;
  const fetchContacts = deps.fetchContacts ?? fetchLeadDataContactsPage;
  const markOffered = deps.markOffered ?? markLeadBaseOffered;
  const now = deps.now ?? Date.now;
  const deadline = now() + (deps.budgetMs ?? 45_000);
  if (!isLeadDataCampaignAudienceEnabled(env)) throw new MeiAudienceError("not_enabled", 503);

  const rpc = rpcFor(request, env, fetchImpl);
  // A empresa vem do banco (campanha da pessoa), nunca do navegador; a porta também
  // confirma Diretoria e campanha em rascunho.
  const guard = (await rpc("eva_campaign_audience_import_guard", {
    p_campaign_id: input.campaignId,
  })) as { empresaId?: string; total?: number; maxTotal?: number } | null;
  if (!guard?.empresaId || !uuid.test(guard.empresaId))
    throw new MeiAudienceError("forbidden", 403);
  const room = Math.max(0, Number(guard.maxTotal ?? 5000) - Number(guard.total ?? 0));
  const onSend = input.whatsappCheck === "on_send";
  // Parte não terá WhatsApp: no modo de checagem no envio, importa o dobro do desejado.
  const target = Math.min(onSend ? input.quantity * 2 : input.quantity, room);

  const filters = nodeFiltersFor(input.filters, input.product, input.pilot, input.whatsappCheck);
  const result: MeiAudienceResult = {
    campaignId: input.campaignId,
    inserted: 0,
    received: 0,
    excluded: {},
    total: Number(guard.total ?? 0),
    pages: 0,
    done: false,
    exhausted: false,
  };
  let cursor: string | null = null;
  let confirmedSeen = 0;
  while (result.inserted < target && result.pages < MEI_AUDIENCE_MAX_PAGES && now() < deadline) {
    let page: LeadDataContactsPage;
    try {
      page = await fetchContacts({
        empresaId: guard.empresaId,
        filters,
        cursor,
        limit: Math.min(BATCH_SIZE, target - result.inserted),
        env,
        fetchImpl,
      });
    } catch {
      throw new MeiAudienceError("lead_data_unavailable", 503);
    }
    result.pages += 1;
    // Regra do dono: só entra quem tem WhatsApp confirmado. O que vier sem a confirmação sai aqui.
    const confirmed = onSend
      ? page.rows
      : page.rows.filter((row) => row.whatsappConfirmed === true);
    confirmedSeen += confirmed.length;
    const unconfirmed = page.rows.length - confirmed.length;
    if (unconfirmed > 0) {
      result.received += unconfirmed;
      result.excluded.sem_whatsapp_confirmado =
        (result.excluded.sem_whatsapp_confirmado ?? 0) + unconfirmed;
    }
    if (confirmed.length > 0) {
      const batch = (await rpc("eva_campaign_import_leads_batch", {
        p_campaign_id: input.campaignId,
        p_batch_key: batchKeyFor(input, cursor),
        p_filters: {
          source: "BASE_LEADS",
          ...input.filters,
          product: input.product ?? "mobimedical",
          ...(onSend ? { whatsapp_check: "on_send" } : {}),
        },
        p_rows: confirmed.map((row) => ({
          cnpj: row.cnpj,
          name: row.name,
          phone: row.phone,
          city: row.city,
          uf: row.uf,
          cnae: row.cnae,
          whatsapp_confirmado: onSend ? row.whatsappConfirmed === true : true,
          faixa: row.faixa ?? null,
          fonte: row.fonte ?? null,
          segment: row.segment || null,
          tipo_pessoa: row.personType ?? null,
          tem_ifood: row.hasIfood ?? null,
          nome_fantasia: row.nomeFantasia ?? null,
          razao_social: row.razaoSocial ?? null,
          porte: row.porte ?? null,
          primeiro_nome: row.primeiroNome ?? null,
          praca: row.praca || null,
        })),
      })) as {
        inserted?: number;
        received?: number;
        excluded?: Record<string, number>;
        total?: number;
      } | null;
      result.inserted += Number(batch?.inserted ?? 0);
      result.received += Number(batch?.received ?? 0);
      result.total = Number(batch?.total ?? result.total);
      for (const [reason, count] of Object.entries(batch?.excluded ?? {}))
        result.excluded[reason] = (result.excluded[reason] ?? 0) + Number(count);
      // Não repetir o mesmo contato em 90 dias: o Cofre marca quem acabou de ser entregue.
      // Falhar aqui não derruba a importação (o banco da Eva já recusa repetidos).
      // Com a flag eva.campanhas_lotes_sequencia ligada, a marcação sai no envio (syncOfferedOnSend):
      // lotes futuros não travam a base por contatos que ainda nem foram abordados.
      const markOnSend = await rpc("eva_campaign_offered_state", {
        p_campaign_id: input.campaignId,
      })
        .then((state) => (state as { markOnSend?: boolean } | null)?.markOnSend === true)
        .catch(() => false);
      if (!markOnSend)
        await markOffered({
          empresaId: guard.empresaId,
          phones: confirmed.map((row) => row.phone),
          env,
          fetchImpl,
        }).catch(() => undefined);
    }
    cursor = page.nextCursor;
    if (!cursor) {
      result.exhausted = true;
      break;
    }
  }
  // Com a checagem de WhatsApp do Cofre desligada (LEAD_BASE_CHECK_ENABLED) ninguém tem a
  // confirmação e a busca termina vazia. Em vez de um "0 contatos" silencioso, a pessoa recebe o
  // motivo. A regra continua: sem WhatsApp confirmado, ninguém entra.
  if (!onSend && target > 0 && result.exhausted && result.inserted === 0 && confirmedSeen === 0)
    throw new MeiAudienceError("whatsapp_check_pending", 409);
  result.done = result.inserted >= target || result.exhausted;
  return result;
}

/**
 * Marca no Cofre quem já recebeu a abertura (envio), para não repetir o contato por 90 dias.
 * Só age com a flag eva.campanhas_lotes_sequencia ligada: o banco devolve lista vazia sem ela.
 * Chamada pela tela de campanhas enquanto aberta; falha do Cofre deixa o contato para a próxima rodada.
 */
export async function syncOfferedOnSend(
  request: Request,
  campaignId: string,
  deps: Deps = {},
): Promise<{ marked: number }> {
  const env = deps.env ?? process.env;
  const fetchImpl = deps.fetchImpl ?? fetch;
  const markOffered = deps.markOffered ?? markLeadBaseOffered;
  if (!isLeadDataCampaignAudienceEnabled(env) || !uuid.test(campaignId)) return { marked: 0 };
  const rpc = rpcFor(request, env, fetchImpl);
  const taken = (await rpc("eva_campaign_offered_take", {
    p_campaign_id: campaignId,
    p_limit: 200,
  })) as { empresaId?: string; phones?: string[] } | null;
  const phones = Array.isArray(taken?.phones) ? taken.phones : [];
  if (!taken?.empresaId || !uuid.test(taken.empresaId) || phones.length === 0) return { marked: 0 };
  await markOffered({ empresaId: taken.empresaId, phones, env, fetchImpl });
  await rpc("eva_campaign_offered_ack", { p_campaign_id: campaignId, p_phones: phones });
  return { marked: phones.length };
}
