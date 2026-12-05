// Comercial → Aquisição (/crm/aquisicao). Esta tela só lê: os dados de anúncio
// (gasto, leads por campanha, conversões, conexões) chegam pelos contratos das
// frentes de captação, conversões, retorno por campanha, abordagem e painéis.
// Enquanto um contrato não existe, o valor é `null` e a tela mostra estado
// vazio, nunca um número inventado. Segredos nunca passam por aqui: só
// "configurado" ou "não".

// Canais canônicos do contrato de dono/canal do lead (frente Painéis).
export type AcquisitionChannel =
  | "ANUNCIO_META"
  | "ANUNCIO_GOOGLE"
  | "SITE"
  | "LANDING"
  | "REDES"
  | "WHATSAPP"
  | "INDICACAO"
  | "IMPORTACAO_LSX"
  | "VENDEDOR"
  | "REVENDA"
  | "FRANQUIA";

export const ACQUISITION_CHANNEL_LABEL: Record<AcquisitionChannel, string> = {
  ANUNCIO_META: "Meta Ads",
  ANUNCIO_GOOGLE: "Google Ads",
  SITE: "Site",
  LANDING: "Landing page",
  REDES: "Redes sociais",
  WHATSAPP: "WhatsApp",
  INDICACAO: "Indicação",
  IMPORTACAO_LSX: "Importação LSX",
  VENDEDOR: "Vendedor",
  REVENDA: "Revenda",
  FRANQUIA: "Franquia",
};

/** Totais de um período. `null` = ainda sem fonte de dados (não é zero). */
export type AcquisitionTotals = {
  leads: number | null;
  conversations: number | null;
  trials: number | null;
  sales: number | null;
  spend: number | null;
  revenue: number | null;
  /** Custo de IA das conversas dos leads (estimativa); entra no CAC, igual ao relatório de ROAS. */
  aiCost?: number | null;
};

export type AcquisitionRatios = {
  cpl: number | null;
  cac: number | null;
  roas: number | null;
};

function ratio(numerator: number | null, denominator: number | null) {
  if (numerator === null || denominator === null || denominator <= 0) return null;
  return numerator / denominator;
}

/**
 * CPL = gasto/leads, CAC = (gasto + custo de IA)/vendas, ROAS = receita/gasto.
 * Mesmas fórmulas de `eva_roas_report`, a fonte única dos números de retorno.
 */
export function acquisitionRatios(totals: AcquisitionTotals): AcquisitionRatios {
  const hasCost = totals.spend !== null || (totals.aiCost ?? 0) > 0;
  return {
    cpl: ratio(totals.spend, totals.leads),
    cac: hasCost ? ratio((totals.spend ?? 0) + (totals.aiCost ?? 0), totals.sales) : null,
    roas: ratio(totals.revenue, totals.spend),
  };
}

export type AcquisitionPeriod = "today" | "week";

export const ACQUISITION_PERIOD_LABEL: Record<AcquisitionPeriod, string> = {
  today: "Hoje",
  week: "Semana",
};

/** Início do dia e da semana (segunda) no fuso de São Paulo, em ISO UTC. */
export function acquisitionPeriodStart(period: AcquisitionPeriod, now = new Date()): string {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    weekday: "short",
  }).formatToParts(now);
  const get = (type: string) => parts.find((part) => part.type === type)?.value ?? "";
  const weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
  const back = period === "week" ? Math.max(0, weekdays.indexOf(get("weekday"))) : 0;
  // São Paulo não tem horário de verão desde 2019: meia-noite local = 03:00 UTC.
  const start = new Date(`${get("year")}-${get("month")}-${get("day")}T03:00:00.000Z`);
  start.setUTCDate(start.getUTCDate() - back);
  return start.toISOString();
}

/** Datas (AAAA-MM-DD, São Paulo) de início e fim do período, para o relatório de ROAS. */
export function acquisitionPeriodDates(period: AcquisitionPeriod, now = new Date()) {
  const day = new Intl.DateTimeFormat("en-CA", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
  });
  return {
    start: day.format(new Date(acquisitionPeriodStart(period, now))),
    end: day.format(now),
  };
}

export function formatAcquisitionMoney(value: number | null) {
  if (value === null) return "—";
  return value.toLocaleString("pt-BR", { style: "currency", currency: "BRL" });
}

export function formatAcquisitionCount(value: number | null) {
  return value === null ? "—" : value.toLocaleString("pt-BR");
}

export function formatAcquisitionRoas(value: number | null) {
  return value === null ? "—" : `${value.toLocaleString("pt-BR", { maximumFractionDigits: 2 })}x`;
}

// ---------------------------------------------------------------- Campanhas

export type AcquisitionCampaignStatus = "active" | "paused" | "ended" | "draft";

export type AcquisitionCampaign = {
  id: string;
  name: string;
  channel: AcquisitionChannel;
  status: AcquisitionCampaignStatus;
  spend: number | null;
  leads: number | null;
  sales: number | null;
  /** Abordagem automática da Eva nesta campanha; `null` = contrato ainda ausente. */
  evaApproachEnabled: boolean | null;
  messageVariant: string | null;
  messageVariants: readonly string[];
};

export const ACQUISITION_CAMPAIGN_STATUS_LABEL: Record<AcquisitionCampaignStatus, string> = {
  active: "Ativa",
  paused: "Pausada",
  ended: "Encerrada",
  draft: "Rascunho",
};

export function campaignCostPerSale(campaign: Pick<AcquisitionCampaign, "spend" | "sales">) {
  return ratio(campaign.spend, campaign.sales);
}

// ---------------------------------------------------------------- Conexões

export type AcquisitionConnectionKey =
  | "meta_lead_ads"
  | "meta_pixel"
  | "meta_capi"
  | "google_ads"
  | "landing_page"
  | "site";

export type AcquisitionConnectionDefinition = {
  key: AcquisitionConnectionKey;
  label: string;
  purpose: string;
  /** Nomes dos segredos que o dono configura. A tela mostra só se existem. */
  secrets: readonly string[];
  docsUrl: string;
};

export const ACQUISITION_CONNECTIONS: readonly AcquisitionConnectionDefinition[] = [
  {
    key: "meta_lead_ads",
    label: "Meta Lead Ads",
    purpose: "Formulários do Facebook e do Instagram entram como lead na Eva.",
    secrets: ["Token da página", "Segredo do webhook"],
    docsUrl: "https://developers.facebook.com/docs/marketing-api/guides/lead-ads/",
  },
  {
    key: "meta_pixel",
    label: "Meta Pixel",
    purpose: "Mede visitas e cadastros na landing page e no site.",
    secrets: ["ID do Pixel"],
    docsUrl: "https://developers.facebook.com/docs/meta-pixel/get-started",
  },
  {
    key: "meta_capi",
    label: "Meta Conversions API",
    purpose: "A Eva avisa o Meta de cadastro e venda para otimizar os anúncios.",
    secrets: ["Token da Conversions API"],
    docsUrl: "https://developers.facebook.com/docs/marketing-api/conversions-api/get-started",
  },
  {
    key: "google_ads",
    label: "Google Ads",
    purpose: "Leads de formulário e conversões offline (cadastro e venda).",
    secrets: ["Developer token", "Conta de cliente", "Credencial OAuth"],
    docsUrl: "https://developers.google.com/google-ads/api/docs/conversions/upload-clicks",
  },
  {
    key: "landing_page",
    label: "Landing pages",
    purpose: "O formulário das landing pages envia o lead direto para a Eva.",
    secrets: ["Chave do formulário"],
    docsUrl: "https://github.com/yattatecnologia/mobimedical",
  },
  {
    key: "site",
    label: "Site",
    purpose: "Formulário e botão de WhatsApp do site, com UTM.",
    secrets: ["Chave do formulário"],
    docsUrl: "https://github.com/yattatecnologia/mobimedical",
  },
];

export type AcquisitionConnectionState = "connected" | "error" | "not_configured" | "unknown";

/** Leitura de uma conexão vinda do contrato de captação. Sem valor de segredo. */
export type AcquisitionConnectionStatus = {
  key: AcquisitionConnectionKey;
  state: AcquisitionConnectionState;
  secretsConfigured: boolean | null;
  lastLeadAt: string | null;
  lastError: string | null;
};

export const ACQUISITION_CONNECTION_STATE_LABEL: Record<AcquisitionConnectionState, string> = {
  connected: "Conectada",
  error: "Com erro",
  not_configured: "Não configurada",
  unknown: "Aguardando integração",
};

export function acquisitionConnectionStatus(
  key: AcquisitionConnectionKey,
  statuses: readonly AcquisitionConnectionStatus[] | null | undefined,
): AcquisitionConnectionStatus {
  return (
    statuses?.find((status) => status.key === key) ?? {
      key,
      state: "unknown",
      secretsConfigured: null,
      lastLeadAt: null,
      lastError: null,
    }
  );
}

/** Resumo para o cartão de Integrações: quantas conexões estão de pé. */
export function acquisitionConnectionsSummary(
  statuses: readonly AcquisitionConnectionStatus[] | null | undefined,
) {
  const all = ACQUISITION_CONNECTIONS.map((item) =>
    acquisitionConnectionStatus(item.key, statuses),
  );
  return {
    total: all.length,
    connected: all.filter((item) => item.state === "connected").length,
    errors: all.filter((item) => item.state === "error").length,
    known: all.some((item) => item.state !== "unknown"),
  };
}

// ---------------------------------------------------------------- Links e formulário

export type AcquisitionUtm = {
  source: string;
  medium: string;
  campaign: string;
  content?: string;
};

export function slugifyUtm(value: string) {
  return value
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "_")
    .replace(/^_+|_+$/g, "")
    .slice(0, 80);
}

function utmEntries(utm: AcquisitionUtm) {
  return [
    ["utm_source", slugifyUtm(utm.source)],
    ["utm_medium", slugifyUtm(utm.medium)],
    ["utm_campaign", slugifyUtm(utm.campaign)],
    ["utm_content", slugifyUtm(utm.content ?? "")],
  ].filter(([, value]) => value) as [string, string][];
}

/** Só dígitos; número com DDD sem o 55 ganha o 55. */
export function normalizeWhatsAppNumber(value: string) {
  const digits = value.replace(/\D/g, "");
  if (digits.length === 10 || digits.length === 11) return `55${digits}`;
  return digits;
}

export function isValidWhatsAppNumber(value: string) {
  const digits = normalizeWhatsAppNumber(value);
  return digits.length >= 12 && digits.length <= 13;
}

/**
 * Link wa.me com a mensagem inicial e um código de origem no fim do texto,
 * para a Eva atribuir a conversa à campanha (o WhatsApp não repassa UTM).
 */
export function buildWhatsAppUtmLink(input: {
  phone: string;
  message: string;
  utm: AcquisitionUtm;
}) {
  const phone = normalizeWhatsAppNumber(input.phone);
  const code = utmEntries(input.utm)
    .map(([, value]) => value)
    .join("|");
  const message = input.message.trim();
  const text = code ? `${message} [${code}]`.trim() : message;
  return `https://wa.me/${phone}?text=${encodeURIComponent(text)}`;
}

export function buildUtmUrl(baseUrl: string, utm: AcquisitionUtm) {
  const url = new URL(baseUrl);
  for (const [key, value] of utmEntries(utm)) url.searchParams.set(key, value);
  return url.toString();
}

function escapeHtmlAttribute(value: string) {
  return value
    .replace(/&/g, "&amp;")
    .replace(/"/g, "&quot;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;");
}

/**
 * Formulário HTML para colar no site ou na landing page. Leva a UTM fixa da
 * campanha e usa a UTM da URL da página quando existir. O endereço de envio
 * vem do contrato de captação; sem ele, a tela não gera o snippet.
 */
export function buildLeadFormSnippet(input: { endpoint: string; utm: AcquisitionUtm }) {
  const hidden = utmEntries(input.utm)
    .map(
      ([key, value]) =>
        `  <input type="hidden" name="${key}" value="${escapeHtmlAttribute(value)}" />`,
    )
    .join("\n");
  return `<form method="post" action="${escapeHtmlAttribute(input.endpoint)}" data-eva-lead-form>
  <input name="nome" placeholder="Seu nome" required />
  <input name="whatsapp" type="tel" placeholder="WhatsApp com DDD" required />
  <input name="email" type="email" placeholder="E-mail (opcional)" />
${hidden}
  <button type="submit">Quero falar com a Eva</button>
</form>
<script>
  (function () {
    var params = new URLSearchParams(location.search);
    document.querySelectorAll("form[data-eva-lead-form] input[type=hidden]").forEach(function (input) {
      if (params.get(input.name)) input.value = params.get(input.name);
    });
  })();
</script>`;
}

// ---------------------------------------------------------------- Leads

export type AcquisitionLeadOwner = "eva" | "seller" | "reseller" | "franchise" | "unassigned";

export const ACQUISITION_LEAD_OWNER_LABEL: Record<AcquisitionLeadOwner, string> = {
  eva: "Eva",
  seller: "Vendedor",
  reseller: "Revenda",
  franchise: "Franquia",
  unassigned: "Sem dono definido",
};

/** Dono no formato do contrato: EVA_INTERNO, VENDEDOR:<id>, REVENDA:<id>, FRANQUIA:<id>. */
export function parseAcquisitionLeadOwner(value: string | null | undefined): AcquisitionLeadOwner {
  if (!value) return "unassigned";
  if (value === "EVA_INTERNO") return "eva";
  const kind = value.split(":", 1)[0];
  if (kind === "VENDEDOR") return "seller";
  if (kind === "REVENDA") return "reseller";
  if (kind === "FRANQUIA") return "franchise";
  return "unassigned";
}

export const ACQUISITION_LEAD_STATUS_LABEL: Record<string, string> = {
  new: "Novo",
  contacted: "Contatado",
  responded: "Respondeu",
  qualified: "Qualificado",
  proposal: "Proposta",
  sold: "Vendido",
  paid: "Pago",
  returned: "Retornou",
  lost: "Perdido",
  blocked: "Bloqueado",
  archived: "Arquivado",
};

export function acquisitionLeadStatusLabel(status: string) {
  return ACQUISITION_LEAD_STATUS_LABEL[status] ?? status;
}

const ROUTING_SOURCE_LABEL: Record<string, string> = {
  campaign_qualified_reply: "Resposta a disparo WhatsApp",
};

export function acquisitionLeadOriginLabel(input: {
  channel?: AcquisitionChannel | null;
  routingSource?: string | null;
}) {
  if (input.channel) return ACQUISITION_CHANNEL_LABEL[input.channel] ?? input.channel;
  if (!input.routingSource) return "Não informada";
  return ROUTING_SOURCE_LABEL[input.routingSource] ?? input.routingSource;
}

/**
 * Enquanto o contrato de dono não publica, o CRM só sabe se há vendedor
 * atribuído. Sem vendedor não quer dizer "Eva": fica "Sem dono definido".
 */
export function acquisitionLeadOwnerFromCrm(lead: { assigned_seller_id: string | null }) {
  return lead.assigned_seller_id ? ("seller" as const) : ("unassigned" as const);
}

export type AcquisitionLead = {
  id: string;
  name: string;
  origin: string;
  campaign: string | null;
  owner: AcquisitionLeadOwner;
  status: string;
  nextActionAt: string | null;
  updatedAt: string;
};

// ---------------------------------------------------------------- Adaptador único

/**
 * Tudo o que a tela mostra, num só formato. Cada bloco diz de onde veio:
 * `contract: null` = a frente dona ainda não publicou o contrato.
 */
export type AcquisitionSnapshot = {
  totals: AcquisitionTotals;
  campaigns: readonly AcquisitionCampaign[] | null;
  connections: readonly AcquisitionConnectionStatus[] | null;
  formEndpoint: string | null;
  leads: readonly AcquisitionLead[];
};

/**
 * Contratos esperados das outras frentes. Quando uma frente publicar o nome
 * (nota `<frente>-contrato.md`), troque `null` pelo nome e ligue a leitura no
 * adaptador (`useAcquisitionSnapshot`). Nada mais muda na tela.
 */
export const ACQUISITION_CONTRACTS = {
  captacao: null as string | null,
  conversoes: null as string | null,
  roi: null as string | null,
  abordagem: null as string | null,
  paineis: null as string | null,
} as const;
