// Integrações → Anúncios: leitura e comandos da tela (/integracoes/anuncios).
// Regra no banco (eva_ads_integrations_status, eva_ads_credential_save/remove,
// eva_ads_integration_set_flag) e na Edge integration-connection-check; aqui só lemos o JSON
// com cuidado e traduzimos códigos para português.
import { supabase } from "@/integrations/supabase/client";
import { evaRpc } from "@/integrations/supabase/rpc";
import { formatBusinessDate } from "@/lib/eva/business-date";
import { rec, str } from "@/lib/eva/json-parse";
import type { RoasReport } from "@/lib/eva/roas";

export type AdsChannel = "meta_ads" | "google_ads" | "conversions" | "whatsapp_cloud";
export const ADS_CHANNELS: AdsChannel[] = [
  "meta_ads",
  "google_ads",
  "conversions",
  "whatsapp_cloud",
];

export type AdsFlag = { key: string; enabled: boolean; updatedAt: string | null };
export type AdsCredential = {
  secretName: string;
  required: boolean;
  kind: "secret" | "id";
  configured: boolean;
  configuredAt: string | null;
  last4: string | null;
};
export type CredentialSource = "vault" | "env" | "missing";
export type AdsCheck = {
  ok: boolean;
  state: "verified" | "error" | "not_configured";
  reason: string;
  sources: Record<string, CredentialSource>;
  checkedAt: string | null;
};
export type AdsChannelStatus = {
  channel: AdsChannel;
  flags: AdsFlag[];
  credentials: AdsCredential[];
  lastSyncAt: string | null;
  lastError: { code: string; at: string | null } | null;
  lastCheck: AdsCheck | null;
};
export type AdsIntegrationsStatus = {
  diretoria: boolean;
  generatedAt: string | null;
  channels: AdsChannelStatus[];
  spendFlag: AdsFlag | null;
};

export const CHANNEL_INFO: Record<AdsChannel, { title: string; description: string }> = {
  meta_ads: {
    title: "Meta Ads",
    description: "Campanhas do Facebook e do Instagram: gasto, contatos e controle de orçamento.",
  },
  google_ads: {
    title: "Google Ads",
    description: "Campanhas do Google: gasto, cliques e conversões por dia.",
  },
  conversions: {
    title: "Conversões",
    description:
      "Avisa a Meta (API de Conversões) e o Google quando o contato vira cadastro, degustação ou PIX pago.",
  },
  whatsapp_cloud: {
    title: "WhatsApp oficial",
    description: "Número oficial da Meta (Cloud API): webhook, modelos de mensagem e envio.",
  },
};

export const CREDENTIAL_LABELS: Record<string, { label: string; hint: string }> = {
  META_ADS_ACCESS_TOKEN: {
    label: "Token de acesso (usuário do sistema)",
    hint: "Business Manager → Usuários do sistema → Gerar token, com ads_read e ads_management.",
  },
  META_ADS_AD_ACCOUNT_ID: {
    label: "ID da conta de anúncios",
    hint: "Números depois de act_ no Gerenciador de Anúncios.",
  },
  META_ADS_APP_SECRET: {
    label: "Chave secreta do app (opcional)",
    hint: "Painel do app na Meta → Configurações → Básico.",
  },
  GOOGLE_ADS_DEVELOPER_TOKEN: {
    label: "Token de desenvolvedor",
    hint: "Google Ads → Ferramentas → Central de API.",
  },
  GOOGLE_ADS_CUSTOMER_ID: {
    label: "ID da conta (10 dígitos)",
    hint: "No topo do Google Ads, no formato 123-456-7890.",
  },
  GOOGLE_ADS_CLIENT_ID: {
    label: "ID do cliente OAuth",
    hint: "Google Cloud → APIs e serviços → Credenciais.",
  },
  GOOGLE_ADS_CLIENT_SECRET: {
    label: "Chave secreta do cliente OAuth",
    hint: "Mesma tela do ID do cliente OAuth.",
  },
  GOOGLE_ADS_REFRESH_TOKEN: {
    label: "Token de atualização (OAuth)",
    hint: "Gerado uma vez ao autorizar a conta do Google Ads.",
  },
  GOOGLE_ADS_LOGIN_CUSTOMER_ID: {
    label: "ID da conta gerente (opcional)",
    hint: "Só se a conta fica dentro de uma conta gerente (MCC).",
  },
  META_CAPI_PIXEL_ID: {
    label: "ID do pixel (conjunto de dados)",
    hint: "Gerenciador de Eventos da Meta → Fontes de dados.",
  },
  META_CAPI_ACCESS_TOKEN: {
    label: "Token da API de Conversões",
    hint: "Gerenciador de Eventos → Configurações → Gerar token de acesso.",
  },
  META_CAPI_TEST_EVENT_CODE: {
    label: "Código de evento de teste (opcional)",
    hint: "Só para conferir na aba Eventos de teste; apague depois.",
  },
  GOOGLE_ADS_CONVERSION_ACTION_LEAD: {
    label: "Ação de conversão: novo contato",
    hint: "Google Ads → Metas → Conversões → ID da ação.",
  },
  GOOGLE_ADS_CONVERSION_ACTION_REGISTRATION: {
    label: "Ação de conversão: cadastro",
    hint: "ID numérico da ação no Google Ads.",
  },
  GOOGLE_ADS_CONVERSION_ACTION_TRIAL: {
    label: "Ação de conversão: degustação",
    hint: "ID numérico da ação no Google Ads.",
  },
  GOOGLE_ADS_CONVERSION_ACTION_PURCHASE: {
    label: "Ação de conversão: compra (PIX pago)",
    hint: "ID numérico da ação no Google Ads.",
  },
  WHATSAPP_CLOUD_ACCESS_TOKEN: {
    label: "Token de acesso (usuário do sistema)",
    hint: "Business Manager → Usuários do sistema, com whatsapp_business_messaging.",
  },
  WHATSAPP_CLOUD_APP_SECRET: {
    label: "Chave secreta do app",
    hint: "Confere a assinatura do webhook. Painel do app → Configurações → Básico.",
  },
  WHATSAPP_CLOUD_VERIFY_TOKEN: {
    label: "Token de verificação do webhook",
    hint: "O mesmo texto colado na configuração do webhook na Meta.",
  },
};

export const FLAG_LABELS: Record<string, string> = {
  "eva.meta_ads": "Leitura e controle das campanhas da Meta",
  "eva.google_ads_sync": "Leitura diária das campanhas do Google",
  "eva.google_ads_controls": "Pausar, ativar e mudar orçamento no Google",
  "eva.ads_conversions": "Envio de conversões para Meta e Google",
  "eva.ads_conversions_google": "Envio de conversões para o Google",
  "eva.whatsapp_cloud": "Número oficial do WhatsApp",
  "eva.ads_spend_import": "Importação diária do gasto (Meta e Google) para o ROI",
};

const MESSAGES: Record<string, string> = {
  ads_integrations_forbidden: "Esta tela é da gestão da empresa.",
  ads_integrations_diretoria_required: "Só a Diretoria pode fazer isso.",
  ads_integrations_reason_required: "Escreva o motivo (pelo menos 5 letras).",
  ads_integrations_credential_invalid: "O valor colado não tem o formato esperado.",
  ads_integrations_unknown_credential: "Credencial desconhecida.",
  ads_integrations_unknown_flag: "Chave desconhecida.",
  authenticated: "Conexão confirmada: o provedor aceitou a credencial.",
  meta_ads_not_configured: "Falta o token de acesso da Meta.",
  meta_ads_version_invalid: "A versão da API da Meta configurada no servidor é inválida.",
  meta_ads_credential_rejected: "A Meta recusou o token. Gere outro no Business Manager.",
  meta_ads_rate_limited: "A Meta pediu uma pausa. Tente de novo em alguns minutos.",
  meta_ads_unavailable: "A Meta está fora do ar agora. Tente de novo mais tarde.",
  meta_ads_unreachable: "Não consegui falar com a Meta agora.",
  google_ads_not_configured: "Faltam credenciais do Google Ads.",
  google_ads_credential_rejected:
    "O Google recusou as credenciais (OAuth ou token de desenvolvedor).",
  google_ads_rate_limited: "O Google pediu uma pausa. Tente de novo em alguns minutos.",
  google_ads_unavailable: "O Google Ads está fora do ar agora.",
  google_ads_unreachable: "Não consegui falar com o Google agora.",
  google_ads_secrets_missing: "Faltam credenciais do Google Ads.",
  conversions_not_configured:
    "Nenhum destino configurado: falta o pixel e o token da Meta ou uma ação do Google.",
  conversions_meta_invalid: "O ID do pixel da Meta não tem o formato esperado.",
  conversions_meta_credential_rejected: "A Meta recusou o token da API de Conversões ou o pixel.",
  conversions_meta_not_found: "A Meta não encontrou esse pixel.",
  conversions_google_credential_rejected: "O Google recusou as credenciais usadas nas conversões.",
  conversions_google_not_configured: "Faltam credenciais do Google para enviar conversões.",
  whatsapp_cloud_not_configured: "Falta o token de acesso do WhatsApp oficial.",
  whatsapp_cloud_number_missing: "Token salvo. Falta cadastrar o número oficial em Dispositivos.",
  whatsapp_cloud_credential_rejected: "A Meta recusou o token do WhatsApp oficial.",
  whatsapp_cloud_not_found: "A Meta não encontrou o número oficial cadastrado.",
  connection_check_rate_limited: "Limite de testes atingido (6 por hora). Tente mais tarde.",
  meta_token_invalid: "A Meta recusou o token. Gere outro no Business Manager.",
  meta_permission_missing: "Falta permissão ao usuário do sistema na Meta.",
  google_ads_unauthorized: "O Google recusou o acesso à conta.",
  google_ads_forbidden: "A conta do Google Ads não deu permissão.",
};

/** Código técnico → frase em português; código desconhecido vira uma frase genérica. */
export function adsMessage(code: string | null | undefined): string {
  if (!code) return "Não foi possível concluir.";
  if (MESSAGES[code]) return MESSAGES[code];
  const key = Object.keys(MESSAGES).find((known) => code.includes(known));
  if (key) return MESSAGES[key];
  if (/rate_limited/.test(code)) return "O provedor pediu uma pausa. Tente de novo mais tarde.";
  if (/unavailable|unreachable|timeout/.test(code)) return "O provedor não respondeu agora.";
  return "O provedor devolveu um erro. Teste a conexão para ver o motivo.";
}

const asChannel = (value: unknown): AdsChannel | null =>
  ADS_CHANNELS.includes(value as AdsChannel) ? (value as AdsChannel) : null;

function parseFlag(raw: unknown): AdsFlag | null {
  const r = rec(raw);
  const key = str(r.key);
  return key ? { key, enabled: r.enabled === true, updatedAt: str(r.updatedAt) } : null;
}

function parseCheck(raw: unknown): AdsCheck | null {
  const r = rec(raw);
  const state = str(r.state);
  if (state !== "verified" && state !== "error" && state !== "not_configured") return null;
  const sources: Record<string, CredentialSource> = {};
  for (const [name, value] of Object.entries(rec(r.sources))) {
    if (value === "vault" || value === "env" || value === "missing") sources[name] = value;
  }
  return {
    ok: r.ok === true,
    state,
    reason: str(r.reason) ?? "",
    sources,
    checkedAt: str(r.checkedAt ?? r.checked_at),
  };
}

export function parseAdsIntegrationsStatus(raw: unknown): AdsIntegrationsStatus {
  const root = rec(raw);
  const list = Array.isArray(root.channels) ? root.channels : [];
  const channels: AdsChannelStatus[] = [];
  for (const item of list) {
    const r = rec(item);
    const channel = asChannel(r.channel);
    if (!channel) continue;
    const error = rec(r.lastError);
    channels.push({
      channel,
      flags: (Array.isArray(r.flags) ? r.flags : [])
        .map(parseFlag)
        .filter((flag): flag is AdsFlag => flag !== null),
      credentials: (Array.isArray(r.credentials) ? r.credentials : []).flatMap((c) => {
        const cr = rec(c);
        const secretName = str(cr.secretName);
        if (!secretName) return [];
        return [
          {
            secretName,
            required: cr.required === true,
            kind: cr.kind === "id" ? ("id" as const) : ("secret" as const),
            configured: cr.configured === true,
            configuredAt: str(cr.configuredAt),
            last4: str(cr.last4),
          },
        ];
      }),
      lastSyncAt: str(r.lastSyncAt),
      lastError: str(error.code) ? { code: str(error.code)!, at: str(error.at) } : null,
      lastCheck: parseCheck(r.lastCheck),
    });
  }
  return {
    diretoria: root.diretoria === true,
    generatedAt: str(root.generatedAt),
    channels,
    spendFlag: parseFlag(root.spendFlag),
  };
}

export type ConnectionState = "connected" | "partial" | "not_connected" | "error";

/**
 * Conectado = toda credencial obrigatória existe (salva aqui ou, pelo último teste, na env
 * do servidor) e o último teste não falhou. Falha no teste = erro. Algumas = parcial.
 */
export function connectionState(status: AdsChannelStatus): ConnectionState {
  const sources = status.lastCheck?.sources ?? {};
  const has = (c: AdsCredential) =>
    c.configured || sources[c.secretName] === "vault" || sources[c.secretName] === "env";
  const required = status.credentials.filter((c) => c.required);
  const present = required.filter(has).length;
  if (status.lastCheck && status.lastCheck.state === "error") return "error";
  if (required.length > 0 && present === required.length) return "connected";
  return present > 0 || status.credentials.some(has) ? "partial" : "not_connected";
}

export const CONNECTION_LABEL: Record<
  ConnectionState,
  { label: string; tone: "success" | "warning" | "neutral" | "danger" }
> = {
  connected: { label: "Conectado", tone: "success" },
  partial: { label: "Configuração incompleta", tone: "warning" },
  not_connected: { label: "Não conectado", tone: "neutral" },
  error: { label: "Conexão com erro", tone: "danger" },
};

const dateTimeFormatter = new Intl.DateTimeFormat("pt-BR", {
  timeZone: "America/Sao_Paulo",
  dateStyle: "short",
  timeStyle: "short",
});

/** "26/10/2026 14:05" no horário de São Paulo; vazio vira o texto pedido. */
export function formatDateTime(value: string | null | undefined, fallback = "Nunca"): string {
  if (!value) return fallback;
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? fallback : dateTimeFormatter.format(date);
}

/** Texto da credencial sem o valor: "Salva em 26/10/2026 · final 1a2b". */
export function credentialText(c: AdsCredential, source?: CredentialSource): string {
  if (c.configured) {
    const tail = c.last4 ? ` · final ${c.last4}` : "";
    return `Salva em ${formatBusinessDate(c.configuredAt, "data desconhecida")}${tail}`;
  }
  if (source === "env") return "Nas variáveis do servidor";
  return c.required ? "Não configurada" : "Opcional, não configurada";
}

/** Gasto de hoje e dos últimos 7 dias por canal, do mesmo relatório do ROI. */
export function spendByChannel(report: RoasReport | null | undefined, channel: string): number {
  return (report?.rows ?? [])
    .filter((row) => row.channel === channel)
    .reduce((total, row) => total + row.spendCents, 0);
}

export function validateCredentialInput(
  c: Pick<AdsCredential, "secretName" | "kind">,
  value: string,
) {
  const v = value.trim();
  if (!v) return "Cole o valor.";
  if (/\s/.test(v)) return "O valor não pode ter espaços nem quebras de linha.";
  if (c.kind === "id") {
    const digits = v.replace(/^act_/, "").replace(/-/g, "");
    if (!/^[0-9]{1,30}$/.test(digits)) return "Use só os números.";
    if (/^GOOGLE_ADS_(LOGIN_)?CUSTOMER_ID$/.test(c.secretName) && digits.length !== 10)
      return "O ID da conta do Google tem 10 dígitos.";
    return null;
  }
  if (v.length < 8 && c.secretName !== "META_CAPI_TEST_EVENT_CODE")
    return "O valor parece curto demais.";
  return null;
}

export function validateReason(reason: string) {
  return reason.trim().length >= 5 ? null : "Escreva o motivo (pelo menos 5 letras).";
}

// ── Chamadas ─────────────────────────────────────────────────────────────────────────────
function fail(error: { message?: string } | null): never {
  throw new Error(adsMessage(/ads_integrations_[a-z_]+/.exec(error?.message ?? "")?.[0] ?? null));
}

export async function fetchAdsIntegrationsStatus(empresaId: string) {
  const { data, error } = await evaRpc("eva_ads_integrations_status", { p_empresa_id: empresaId });
  if (error) fail(error);
  return parseAdsIntegrationsStatus(data);
}

export async function saveAdsCredential(input: {
  empresaId: string;
  secretName: string;
  value: string;
  reason: string;
}) {
  const { data, error } = await evaRpc("eva_ads_credential_save", {
    p_empresa_id: input.empresaId,
    p_secret_name: input.secretName,
    p_value: input.value.trim(),
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
  return rec(data);
}

export async function removeAdsCredential(input: {
  empresaId: string;
  secretName: string;
  reason: string;
}) {
  const { error } = await evaRpc("eva_ads_credential_remove", {
    p_empresa_id: input.empresaId,
    p_secret_name: input.secretName,
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
}

export async function setAdsFlag(input: {
  empresaId: string;
  flagKey: string;
  enabled: boolean;
  reason: string;
}) {
  const { data, error } = await evaRpc("eva_ads_integration_set_flag", {
    p_empresa_id: input.empresaId,
    p_flag_key: input.flagKey,
    p_enabled: input.enabled,
    p_reason: input.reason.trim(),
  });
  if (error) fail(error);
  return parseFlag(data);
}

export type AdsTestResult = {
  ok: boolean;
  state: AdsCheck["state"];
  reason: string;
  message: string;
};

export async function testAdsConnection(
  empresaId: string,
  channel: AdsChannel,
): Promise<AdsTestResult> {
  const { data, error } = await supabase.functions.invoke("integration-connection-check", {
    body: { empresa_id: empresaId, action: "check", provider: channel },
  });
  let payload = rec(data);
  if (error) {
    const context = (error as { context?: Response }).context;
    payload =
      context && typeof context.json === "function"
        ? rec(
            await context
              .clone()
              .json()
              .catch(() => null),
          )
        : {};
    const code = str(rec(payload.error).code) ?? str(payload.code);
    if (!str(payload.state)) {
      if (code === "forbidden")
        throw new Error("O teste de conexão é da Diretoria, com o Centro de Integrações ligado.");
      throw new Error(code ? adsMessage(code) : "Não foi possível testar agora.");
    }
  }
  const check = parseCheck(payload);
  if (!check) throw new Error("Não foi possível testar agora.");
  return {
    ok: check.ok,
    state: check.state,
    reason: check.reason,
    message: adsMessage(check.reason),
  };
}

// ── Prontidão da captação ────────────────────────────────────────────────────────────────
// RPC eva_acquisition_connections (migration 20261101110000): estado de cada porta de entrada de
// lead e os prerequisitos que faltam. Só lemos o JSON com cuidado; nunca vem valor de segredo.
export type ReadinessKey =
  | "meta_lead_ads"
  | "meta_pixel"
  | "meta_capi"
  | "google_ads"
  | "landing_page"
  | "site"
  | "whatsapp_ctwa";
export type ReadinessState = "connected" | "unknown" | "not_configured" | "error";
export type ReadinessItem = {
  key: ReadinessKey;
  state: ReadinessState;
  lastLeadAt: string | null;
  lastError: string | null;
  prerequisites: { code: string; ok: boolean }[];
};
export type ReadinessTone = "success" | "warning" | "danger";
export type ReadinessSummary = { tone: ReadinessTone; title: string; reasons: string[] };

export const READINESS_LABELS: Record<ReadinessKey, string> = {
  meta_lead_ads: "Formulário de contato da Meta",
  meta_pixel: "Pixel da Meta no site",
  meta_capi: "Conversões para a Meta",
  google_ads: "Google Ads",
  landing_page: "Página de captação",
  site: "Site",
  whatsapp_ctwa: "Anúncio que abre o WhatsApp",
};

/** Fora desta fase (só Meta): aparecem como "Desligado nesta fase" e nunca entram no semáforo. */
export const PHASE_OFF_LABEL = "Desligado nesta fase";
export const PHASE_OFF_READINESS: readonly ReadinessKey[] = ["google_ads"];
export const PHASE_OFF_CHANNELS: readonly AdsChannel[] = ["google_ads", "whatsapp_cloud"];

export const PREREQUISITE_MESSAGES: Record<string, string> = {
  sem_fonte: "A captação está ligada, mas não há nenhuma fonte ativa (site, página ou Meta).",
  sem_pagina_meta: "Falta cadastrar a página do Facebook na fonte dos anúncios da Meta.",
  sem_campanha_liberada: "A abordagem automática está ligada, mas nenhuma campanha foi liberada.",
  sem_credencial: "Está ligado, mas faltam as credenciais.",
};

const READINESS_KEYS = Object.keys(READINESS_LABELS) as ReadinessKey[];
const READINESS_STATES: ReadinessState[] = ["connected", "unknown", "not_configured", "error"];

export function parseReadiness(raw: unknown): ReadinessItem[] {
  if (!Array.isArray(raw)) return [];
  return raw.flatMap((item) => {
    const r = rec(item);
    const key = READINESS_KEYS.find((known) => known === r.key);
    const state = READINESS_STATES.find((known) => known === r.state);
    if (!key || !state) return [];
    return [
      {
        key,
        state,
        lastLeadAt: str(r.lastLeadAt),
        lastError: str(r.lastError),
        prerequisites: (Array.isArray(r.prerequisites) ? r.prerequisites : []).flatMap((p) => {
          const pr = rec(p);
          const code = str(pr.code);
          return code ? [{ code, ok: pr.ok !== false }] : [];
        }),
      },
    ];
  });
}

/** Vermelho = algo ligado que não funciona; amarelo = ainda sem lead provando a entrada; verde = tudo certo. */
export function readinessSummary(items: readonly ReadinessItem[]): ReadinessSummary {
  const problems: string[] = [];
  const active = items.filter((item) => !PHASE_OFF_READINESS.includes(item.key));
  for (const item of active) {
    const label = READINESS_LABELS[item.key];
    for (const p of item.prerequisites) {
      if (!p.ok)
        problems.push(`${label}: ${PREREQUISITE_MESSAGES[p.code] ?? "falta uma configuração."}`);
    }
    if (item.state === "error") problems.push(`${label}: ${adsMessage(item.lastError)}`);
  }
  if (problems.length > 0) {
    return { tone: "danger", title: "Há algo ligado que não vai funcionar", reasons: problems };
  }
  const waiting = active
    .filter((item) => item.state === "unknown")
    .map(
      (item) =>
        `${READINESS_LABELS[item.key]}: configurado, mas ainda sem nenhum contato recebido.`,
    );
  if (!active.some((item) => item.state === "connected")) {
    return {
      tone: "warning",
      title: "Nenhuma entrada de contatos confirmada ainda",
      reasons: waiting.length ? waiting : ["Nenhum canal de captação está configurado."],
    };
  }
  if (waiting.length > 0) {
    return { tone: "warning", title: "Falta confirmar alguma entrada", reasons: waiting };
  }
  return { tone: "success", title: "Captação pronta", reasons: [] };
}

export async function fetchAcquisitionReadiness(empresaId: string) {
  const { data, error } = await evaRpc("eva_acquisition_connections", { p_empresa_id: empresaId });
  if (error) throw new Error("Não consegui ler a prontidão da captação agora.");
  return parseReadiness(data);
}
