// Integrações (/integracoes): o catálogo dos cartões, o selo de cada um e a regra do
// botão "Verificar tudo". Tudo aqui é função pura: sem rede, sem segredo. O segredo nunca
// chega ao navegador; a tela só sabe "cadastrada: sim ou não".
import {
  connectionState,
  type AdsChannel,
  type AdsIntegrationsStatus,
} from "@/lib/eva/ads-integrations";
import type { IntegrationConnectionProvider } from "@/lib/eva/v11/integration-connections";

export type IntegrationKey =
  | "asaas"
  | "uazapi"
  | "whatsapp-oficial"
  | "salvy"
  | "automind"
  | "lsx"
  | "brasilnfe"
  | "resend"
  | "elevenlabs"
  | "meta-lead-ads"
  | "meta-pixel"
  | "meta-capi"
  | "google-ads"
  | "landing-pages"
  | "site"
  | "base-de-leads";

export type IntegrationBadge = "working" | "error" | "off" | "unverified";

export const BADGE_LABEL: Record<IntegrationBadge, string> = {
  working: "Funcionando",
  error: "Com erro",
  off: "Desligado",
  unverified: "Não verificado",
};

export const BADGE_TONE: Record<IntegrationBadge, "success" | "danger" | "warning" | "neutral"> = {
  working: "success",
  error: "danger",
  off: "warning",
  unverified: "neutral",
};

/** Como o botão "Verificar tudo" testa o cartão. `none` = não existe teste para ele. */
export type IntegrationVerifier =
  | { kind: "asaas" }
  | { kind: "connection"; provider: IntegrationConnectionProvider }
  | { kind: "ads"; channel: AdsChannel }
  | { kind: "none" };

export type IntegrationDefinition = {
  key: IntegrationKey;
  name: string;
  /** Uma linha: para que serve. */
  purpose: string;
  verifier: IntegrationVerifier;
  /** O que a integração faz na Eva e onde aparece. */
  usage: readonly string[];
  /** Limites e custos em frases curtas. */
  limits: readonly string[];
};

const VERIFY_LIMIT = "Verificação de conexão: até 6 por hora.";

export const INTEGRATIONS: readonly IntegrationDefinition[] = [
  {
    key: "asaas",
    name: "Asaas",
    purpose: "Cobrança por PIX e assinatura dos planos.",
    verifier: { kind: "asaas" },
    usage: [
      "Gera o PIX e a assinatura de cada cliente.",
      "Avisa a Eva quando o pagamento cai: aparece no Financeiro.",
    ],
    limits: ["Verificação de conexão: até 3 por hora.", "A tarifa por cobrança é do Asaas."],
  },
  {
    key: "uazapi",
    name: "WhatsApp (UAZAPI)",
    purpose: "Envio e recebimento das mensagens da Eva e dos vendedores.",
    verifier: { kind: "connection", provider: "uazapi" },
    usage: [
      "Cada chip é um WhatsApp ligado à Eva.",
      "As conversas aparecem no Atendimento e nas Campanhas.",
    ],
    limits: [VERIFY_LIMIT, "Cada chip tem limite diário de envios."],
  },
  {
    key: "whatsapp-oficial",
    name: "WhatsApp oficial",
    purpose: "Número oficial da Meta para atendimento, código de acesso e cobrança.",
    verifier: { kind: "ads", channel: "whatsapp_cloud" },
    usage: [
      "Envia modelos de mensagem aprovados pela Meta.",
      "O disparo em massa continua nos chips.",
    ],
    limits: [VERIFY_LIMIT, "A Meta cobra por conversa; o custo estimado aparece nos ajustes."],
  },
  {
    key: "salvy",
    name: "Salvy",
    purpose: "Compra e inventário de números de telefone para os chips.",
    verifier: { kind: "connection", provider: "salvy" },
    usage: ["Fornece o número de cada chip novo.", "Os chips aparecem em Chips."],
    limits: [VERIFY_LIMIT, "Cada número tem custo mensal; o orçamento limita a compra."],
  },
  {
    key: "automind",
    name: "Automind",
    purpose: "Aquece os chips novos antes de eles falarem com clientes.",
    verifier: { kind: "none" },
    usage: ["Chip novo passa alguns dias aquecendo.", "Depois entra no rodízio de venda."],
    limits: ["Dias de aquecimento por chip: ajustável aqui.", "Só roda com a trava liberada."],
  },
  {
    key: "lsx",
    name: "MobiMedical / LSX",
    purpose:
      "Clínica parceira (fornecedor): cadastro, agenda, pronto atendimento e custo por vida.",
    verifier: { kind: "connection", provider: "lsx" },
    usage: ["Cada cliente MobiMedical é cadastrado na clínica.", "A agenda aparece na Clínica."],
    limits: [VERIFY_LIMIT, "O custo por vida e o custo mensal estimado ficam nesta página."],
  },
  {
    key: "brasilnfe",
    name: "BrasilNFe",
    purpose: "Emite a nota fiscal de serviço de cada venda.",
    verifier: { kind: "none" },
    usage: [
      "Emite a NFS-e depois do pagamento.",
      "As notas aparecem em Financeiro, Notas fiscais.",
    ],
    limits: ["Sem teste de conexão: a emissão de uma nota mostra se está funcionando."],
  },
  {
    key: "resend",
    name: "Resend",
    purpose: "Envio dos e-mails de campanha e dos relatórios.",
    verifier: { kind: "connection", provider: "resend" },
    usage: ["Envia e-mails da Eva.", "Os eventos de entrega voltam para a Eva."],
    limits: [VERIFY_LIMIT, "O plano do Resend limita os e-mails por mês."],
  },
  {
    key: "elevenlabs",
    name: "ElevenLabs",
    purpose: "Transforma o áudio do cliente em texto para a Eva entender.",
    verifier: { kind: "none" },
    usage: ["A Eva lê os áudios recebidos no WhatsApp.", "O texto aparece na conversa."],
    limits: ["Cobrado por minuto de áudio.", "Tamanho máximo do áudio é fixo."],
  },
  {
    key: "meta-lead-ads",
    name: "Meta Lead Ads",
    purpose: "Formulários do Facebook e do Instagram viram lead na Eva.",
    verifier: { kind: "ads", channel: "meta_ads" },
    usage: ["Cada formulário preenchido vira um lead.", "Os leads aparecem em Aquisição."],
    limits: [VERIFY_LIMIT, "O gasto é da sua conta de anúncios da Meta."],
  },
  {
    key: "meta-pixel",
    name: "Meta Pixel",
    purpose: "Mede visitas e cadastros na landing page e no site.",
    verifier: { kind: "ads", channel: "conversions" },
    usage: ["Conta visitas e cadastros.", "Ajuda a Meta a achar mais gente parecida."],
    limits: [VERIFY_LIMIT, "Sem custo próprio."],
  },
  {
    key: "meta-capi",
    name: "Meta Conversions API",
    purpose: "A Eva avisa a Meta de cada cadastro e venda para melhorar os anúncios.",
    verifier: { kind: "ads", channel: "conversions" },
    usage: ["Envia cadastro, degustação e PIX pago para a Meta.", "Melhora o custo por lead."],
    limits: [VERIFY_LIMIT, "Sem custo próprio."],
  },
  {
    key: "google-ads",
    name: "Google Ads",
    purpose: "Gasto e conversões das campanhas do Google.",
    verifier: { kind: "ads", channel: "google_ads" },
    usage: [
      "Traz o gasto diário para o retorno por campanha.",
      "Os números aparecem em Aquisição.",
    ],
    limits: [VERIFY_LIMIT, "O gasto é da sua conta do Google Ads."],
  },
  {
    key: "landing-pages",
    name: "Landing pages",
    purpose: "O formulário das landing pages envia o lead direto para a Eva.",
    verifier: { kind: "none" },
    usage: ["Cada cadastro vira lead com a origem do anúncio.", "Aparece em Aquisição."],
    limits: ["Sem custo próprio."],
  },
  {
    key: "site",
    name: "Site",
    purpose: "Formulário e botão de WhatsApp do site, com a origem de cada visita.",
    verifier: { kind: "none" },
    usage: ["Cada contato do site vira lead.", "Aparece em Aquisição."],
    limits: ["Sem custo próprio."],
  },
  {
    key: "base-de-leads",
    name: "Base de Leads",
    purpose: "A base de empresas para prospecção: Receita Federal, iFood e Aiqfome.",
    verifier: { kind: "none" },
    usage: ["Alimenta as listas das campanhas.", "Cada fonte tem seus ajustes aqui."],
    limits: ["A coleta das fontes externas é feita pela equipe técnica."],
  },
];

export const INTEGRATION_KEYS: readonly IntegrationKey[] = INTEGRATIONS.map((item) => item.key);

export function integrationByKey(value: string | null | undefined): IntegrationDefinition | null {
  return INTEGRATIONS.find((item) => item.key === value) ?? null;
}

// ---------------------------------------------------------------- Selos

export type CheckState = "verified" | "error" | "not_configured";
export type CheckOutcome = { state: CheckState; checkedAt?: string; message?: string };

/** Identificador do teste: cartões que dividem o mesmo teste (Pixel e API) usam um só. */
export function verifierId(verifier: IntegrationVerifier): string | null {
  if (verifier.kind === "asaas") return "asaas";
  if (verifier.kind === "connection") return `connection:${verifier.provider}`;
  if (verifier.kind === "ads") return `ads:${verifier.channel}`;
  return null;
}

export type IntegrationSignals = {
  /** Resultado dos testes feitos nesta tela, por `verifierId`. */
  checks: Readonly<Record<string, CheckOutcome | undefined>>;
  ads?: AdsIntegrationsStatus;
  voice?: { state: "disabled" | "waiting_for_receipt" | "operational" };
  automind?: { enabled: boolean; hasError: boolean };
  leadBase?: { catalogEnabled: boolean; enrichmentEnabled: boolean } | null;
};

function badgeFromCheck(outcome: CheckOutcome | undefined): IntegrationBadge | null {
  if (!outcome) return null;
  if (outcome.state === "verified") return "working";
  if (outcome.state === "not_configured") return "off";
  return "error";
}

function badgeFromAds(channel: AdsChannel, ads: AdsIntegrationsStatus | undefined) {
  const status = ads?.channels.find((item) => item.channel === channel);
  if (!status) return null;
  const state = connectionState(status);
  if (state === "error") return "error" as const;
  if (state === "not_connected") return "off" as const;
  if (status.flags.length > 0 && status.flags.every((flag) => !flag.enabled)) return "off" as const;
  if (state === "connected" && status.lastCheck?.state === "verified") return "working" as const;
  return "unverified" as const;
}

export function integrationBadge(
  item: IntegrationDefinition,
  signals: IntegrationSignals,
): IntegrationBadge {
  const id = verifierId(item.verifier);
  const fresh = id ? badgeFromCheck(signals.checks[id]) : null;
  if (fresh) return fresh;
  if (item.verifier.kind === "ads") {
    return badgeFromAds(item.verifier.channel, signals.ads) ?? "unverified";
  }
  if (item.key === "elevenlabs") {
    if (signals.voice?.state === "operational") return "working";
    if (signals.voice?.state === "disabled") return "off";
    return "unverified";
  }
  if (item.key === "automind") {
    if (!signals.automind) return "unverified";
    if (!signals.automind.enabled) return "off";
    return signals.automind.hasError ? "error" : "working";
  }
  if (item.key === "base-de-leads") {
    if (!signals.leadBase) return "unverified";
    return signals.leadBase.catalogEnabled || signals.leadBase.enrichmentEnabled
      ? "working"
      : "off";
  }
  return "unverified";
}

export function badgeCounts(badges: readonly IntegrationBadge[]) {
  const count = (badge: IntegrationBadge) => badges.filter((item) => item === badge).length;
  return {
    total: badges.length,
    working: count("working"),
    error: count("error"),
    off: count("off"),
    unverified: count("unverified"),
  };
}

// ---------------------------------------------------------------- Verificar tudo

/** Limite por hora de cada teste (o servidor também recusa acima disso). */
export const VERIFY_LIMIT_PER_HOUR: Record<string, number> = { asaas: 3 };
export const DEFAULT_VERIFY_LIMIT_PER_HOUR = 6;
const HOUR_MS = 60 * 60 * 1000;

export function verifyLimitFor(id: string) {
  return VERIFY_LIMIT_PER_HOUR[id] ?? DEFAULT_VERIFY_LIMIT_PER_HOUR;
}

/** Testes feitos na última hora (ms desde 1970), por `verifierId`. */
export type VerifyHistory = Record<string, number[]>;

export function recentChecks(history: VerifyHistory, id: string, now = Date.now()) {
  return (history[id] ?? []).filter((at) => now - at < HOUR_MS);
}

export function canVerify(history: VerifyHistory, id: string, now = Date.now()) {
  return recentChecks(history, id, now).length < verifyLimitFor(id);
}

export function recordCheck(history: VerifyHistory, id: string, now = Date.now()): VerifyHistory {
  return { ...history, [id]: [...recentChecks(history, id, now), now] };
}

/** Os testes únicos de um conjunto de cartões, sem repetir o que dois cartões dividem. */
export function uniqueVerifiers(items: readonly IntegrationDefinition[] = INTEGRATIONS) {
  const seen = new Map<string, IntegrationVerifier>();
  for (const item of items) {
    const id = verifierId(item.verifier);
    if (id && !seen.has(id)) seen.set(id, item.verifier);
  }
  return [...seen.entries()].map(([id, verifier]) => ({ id, verifier }));
}

export type VerifyRunner = (verifier: IntegrationVerifier) => Promise<CheckOutcome>;

export type VerifyAllResult = {
  outcomes: Record<string, CheckOutcome>;
  /** Pulados porque o limite por hora já foi usado. */
  skippedByLimit: string[];
  /** O teste falhou ao ser feito (rede, limite do servidor); o selo anterior fica. */
  couldNotRun: string[];
  history: VerifyHistory;
};

const isLimitError = (error: unknown) =>
  error instanceof Error && /limite|rate/i.test(error.message);

/**
 * Roda cada teste uma vez, em fila, pulando o que já estourou o limite da hora.
 * Um teste que falha ao rodar não derruba os outros.
 */
export async function verifyAll(
  run: VerifyRunner,
  history: VerifyHistory,
  now: () => number = Date.now,
): Promise<VerifyAllResult> {
  const result: VerifyAllResult = {
    outcomes: {},
    skippedByLimit: [],
    couldNotRun: [],
    history,
  };
  for (const { id, verifier } of uniqueVerifiers()) {
    if (!canVerify(result.history, id, now())) {
      result.skippedByLimit.push(id);
      continue;
    }
    result.history = recordCheck(result.history, id, now());
    try {
      result.outcomes[id] = await run(verifier);
    } catch (error) {
      (isLimitError(error) ? result.skippedByLimit : result.couldNotRun).push(id);
    }
  }
  return result;
}

/** Frase curta com o resultado: "12 funcionando, 1 com erro, 3 não verificados". */
export function summarizeBadges(badges: readonly IntegrationBadge[]) {
  const c = badgeCounts(badges);
  const parts = [
    `${c.working} de ${c.total} funcionando`,
    c.error ? `${c.error} com erro` : null,
    c.off ? `${c.off} desligado${c.off > 1 ? "s" : ""}` : null,
    c.unverified ? `${c.unverified} não verificado${c.unverified > 1 ? "s" : ""}` : null,
  ].filter(Boolean);
  return parts.join(" · ");
}

const HISTORY_KEY = "eva.integracoes.verificacoes";

export function loadVerifyHistory(): VerifyHistory {
  try {
    const raw = window.localStorage.getItem(HISTORY_KEY);
    const parsed = raw ? (JSON.parse(raw) as unknown) : null;
    if (!parsed || typeof parsed !== "object") return {};
    const clean: VerifyHistory = {};
    for (const [id, values] of Object.entries(parsed as Record<string, unknown>)) {
      if (Array.isArray(values))
        clean[id] = values.filter((value): value is number => typeof value === "number");
    }
    return clean;
  } catch {
    return {};
  }
}

export function saveVerifyHistory(history: VerifyHistory) {
  try {
    window.localStorage.setItem(HISTORY_KEY, JSON.stringify(history));
  } catch {
    // Sem armazenamento local: o servidor continua aplicando o limite.
  }
}
