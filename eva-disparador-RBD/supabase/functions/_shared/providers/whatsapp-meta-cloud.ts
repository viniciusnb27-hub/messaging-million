/**
 * Adaptador do WhatsApp oficial (WhatsApp Cloud API da Meta), provedor "meta_cloud".
 *
 * Interface de domínio (`OfficialWhatsAppProvider`) sem tipo da Meta vazando: quem chama
 * manda telefone, texto, template ou mídia e recebe o id da mensagem (wamid) ou um
 * `MetaCloudProviderError` já classificado.
 *
 * O disparo em massa continua na UAZAPI. O número oficial serve para atendimento, OTP e
 * cobrança, escolhidos pela Diretoria, e fica fora do rodízio de disparo.
 *
 * Janela de 24 horas: texto livre e mídia só saem até 24 horas depois da última mensagem do
 * cliente. Fora dela só sai template aprovado. A Meta recusa com o código 131047, que vira
 * `janela_24h_fechada` (sem retentativa).
 *
 * Retentativa: desligada (`NO_RETRY`), como os outros adaptadores. Quem retenta é a fila.
 */
import {
  type FetchLike,
  NO_RETRY,
  type ProviderRuntime,
  ProviderTransportError,
  type RetryPolicy,
  callProvider,
  fetchProvider,
} from "./core.ts";

export const META_GRAPH_BASE_URL = "https://graph.facebook.com";
export const META_GRAPH_DEFAULT_VERSION = "v23.0";
const META_TIMEOUT_MS = 15_000;
/** Janela de atendimento da Meta: 24 horas depois da última mensagem do cliente. */
export const CUSTOMER_SERVICE_WINDOW_MS = 24 * 60 * 60 * 1000;

export type MetaCloudFailureCategory =
  | "validation"
  | "window_closed"
  | "template"
  | "auth"
  | "licensing"
  | "disconnected"
  | "rate_limit"
  | "unavailable"
  | "timeout"
  | "unknown";

export class MetaCloudProviderError extends Error {
  constructor(
    public readonly status: number | null,
    public readonly category: MetaCloudFailureCategory,
    public readonly outcome: "rejected" | "retryable" | "unknown",
    public readonly code: string,
    /** Código numérico da Meta (error.code), quando veio. */
    public readonly metaCode: number | null = null,
  ) {
    super(`Meta Cloud API: ${code}`);
    this.name = "MetaCloudProviderError";
  }
}

export type MetaCloudConfig = {
  /** Token do System User (segredo WHATSAPP_CLOUD_ACCESS_TOKEN). */
  accessToken: string;
  /** Phone Number ID do número oficial (fica em devices.instance_name). */
  phoneNumberId: string;
  graphVersion?: string;
  timeoutMs?: number;
};

export type TemplateParameter =
  | { type: "text"; text: string }
  | { type: "currency"; fallbackValue: string; code: string; amount1000: number }
  | { type: "date_time"; fallbackValue: string };

export type TemplateMessage = {
  name: string;
  /** Código de idioma aprovado, ex.: "pt_BR". */
  language: string;
  /** Variáveis do corpo, na ordem {{1}}, {{2}}, ... */
  bodyParameters?: TemplateParameter[];
  /** Variáveis do cabeçalho de texto. */
  headerParameters?: TemplateParameter[];
  /** Mídia do cabeçalho (template com imagem, vídeo ou documento). */
  headerMedia?: { type: "image" | "video" | "document"; link: string; filename?: string };
  /** Botões: código OTP de cópia, URL dinâmica ou payload de resposta rápida. */
  buttons?: Array<
    | { subType: "url"; index: number; text: string }
    | { subType: "quick_reply"; index: number; payload: string }
    | { subType: "copy_code" | "otp"; index: number; code: string }
  >;
};

export type OfficialMediaType = "image" | "video" | "audio" | "document" | "sticker";

export type OfficialSendResult = { messageId: string; waId: string | null };

export type OfficialNumberStatus = {
  displayPhoneNumber: string | null;
  verifiedName: string | null;
  qualityRating: string | null;
  messagingLimitTier: string | null;
  nameStatus: string | null;
};

export interface OfficialWhatsAppProvider {
  sendText(
    to: string,
    text: string,
    options?: { previewUrl?: boolean },
  ): Promise<OfficialSendResult>;
  sendTemplate(to: string, template: TemplateMessage): Promise<OfficialSendResult>;
  sendMedia(
    to: string,
    media: { type: OfficialMediaType; link: string; caption?: string; filename?: string },
  ): Promise<OfficialSendResult>;
  markAsRead(messageId: string): Promise<void>;
  getNumberStatus(): Promise<OfficialNumberStatus>;
}

/** Texto livre e mídia só dentro da janela de 24 horas da última mensagem do cliente. */
export function isCustomerServiceWindowOpen(
  lastInboundAt: string | Date | null | undefined,
  now: Date = new Date(),
): boolean {
  if (!lastInboundAt) return false;
  const last = lastInboundAt instanceof Date ? lastInboundAt : new Date(lastInboundAt);
  const elapsed = now.getTime() - last.getTime();
  return Number.isFinite(elapsed) && elapsed >= 0 && elapsed < CUSTOMER_SERVICE_WINDOW_MS;
}

/** Telefone no formato da Meta: só dígitos, com DDI (ex.: 5511999990000). */
export function metaRecipient(phone: string): string {
  const digits = String(phone ?? "")
    .replace(/@.*$/, "")
    .replace(/\D/g, "");
  if (digits.length < 10 || digits.length > 15) {
    throw new MetaCloudProviderError(null, "validation", "rejected", "telefone_invalido");
  }
  return digits;
}

/**
 * Classifica o erro da Meta pelo código (error.code). Referência: "Cloud API Error Codes"
 * na documentação da Meta.
 */
export function classifyMetaFailure(
  status: number,
  metaCode: number | null,
): MetaCloudProviderError {
  const make = (
    category: MetaCloudFailureCategory,
    outcome: "rejected" | "retryable" | "unknown",
    code: string,
  ) => new MetaCloudProviderError(status, category, outcome, code, metaCode);

  if (metaCode === 131047) return make("window_closed", "rejected", "janela_24h_fechada");
  if (metaCode !== null && metaCode >= 132000 && metaCode <= 132999) {
    return make("template", "rejected", "template_invalido");
  }
  if (metaCode === 190 || metaCode === 10 || metaCode === 200 || status === 401) {
    return make("auth", "rejected", "token_recusado");
  }
  if (metaCode === 4 || metaCode === 80007 || metaCode === 130429 || metaCode === 131048) {
    return make("rate_limit", "retryable", "limite_de_envio");
  }
  if (metaCode === 131056) return make("rate_limit", "retryable", "limite_por_contato");
  if (metaCode === 368 || metaCode === 131031)
    return make("licensing", "rejected", "conta_bloqueada");
  if (metaCode === 133010) return make("disconnected", "rejected", "numero_nao_registrado");
  if (metaCode === 131026) return make("validation", "rejected", "destinatario_indisponivel");
  if (metaCode === 131051) return make("validation", "rejected", "tipo_nao_suportado");
  if (metaCode === 100 || metaCode === 131008 || metaCode === 131009) {
    return make("validation", "rejected", "parametro_invalido");
  }
  if (metaCode === 1 || metaCode === 2 || metaCode === 131000 || metaCode === 131016) {
    return make("unavailable", "retryable", "meta_indisponivel");
  }
  if (status === 429) return make("rate_limit", "retryable", "limite_de_envio");
  if (status >= 500) return make("unavailable", "retryable", "meta_indisponivel");
  if (status === 403) return make("auth", "rejected", "sem_permissao");
  if (status >= 400) return make("validation", "rejected", "requisicao_recusada");
  return make("unknown", "unknown", "falha_desconhecida");
}

function templateParameter(parameter: TemplateParameter) {
  if (parameter.type === "text") return { type: "text", text: parameter.text };
  if (parameter.type === "currency") {
    return {
      type: "currency",
      currency: {
        fallback_value: parameter.fallbackValue,
        code: parameter.code,
        amount_1000: Math.round(parameter.amount1000),
      },
    };
  }
  return { type: "date_time", date_time: { fallback_value: parameter.fallbackValue } };
}

/** Corpo da chamada de template, no formato da Cloud API. */
export function buildTemplatePayload(to: string, template: TemplateMessage) {
  if (!/^[a-z0-9_]{1,512}$/.test(template.name)) {
    throw new MetaCloudProviderError(null, "template", "rejected", "nome_de_template_invalido");
  }
  const components: Array<Record<string, unknown>> = [];
  if (template.headerMedia) {
    components.push({
      type: "header",
      parameters: [
        {
          type: template.headerMedia.type,
          [template.headerMedia.type]: {
            link: template.headerMedia.link,
            ...(template.headerMedia.filename ? { filename: template.headerMedia.filename } : {}),
          },
        },
      ],
    });
  } else if (template.headerParameters?.length) {
    components.push({
      type: "header",
      parameters: template.headerParameters.map(templateParameter),
    });
  }
  if (template.bodyParameters?.length) {
    components.push({ type: "body", parameters: template.bodyParameters.map(templateParameter) });
  }
  for (const button of template.buttons ?? []) {
    if (button.subType === "url") {
      components.push({
        type: "button",
        sub_type: "url",
        index: String(button.index),
        parameters: [{ type: "text", text: button.text }],
      });
    } else if (button.subType === "quick_reply") {
      components.push({
        type: "button",
        sub_type: "quick_reply",
        index: String(button.index),
        parameters: [{ type: "payload", payload: button.payload }],
      });
    } else {
      // Template de autenticação (OTP): o código vai no corpo e no botão de cópia.
      components.push({
        type: "button",
        sub_type: "url",
        index: String(button.index),
        parameters: [{ type: "text", text: button.code }],
      });
    }
  }
  return {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: metaRecipient(to),
    type: "template",
    template: {
      name: template.name,
      language: { code: template.language },
      ...(components.length > 0 ? { components } : {}),
    },
  };
}

export function buildMediaPayload(
  to: string,
  media: { type: OfficialMediaType; link: string; caption?: string; filename?: string },
) {
  const object: Record<string, unknown> = { link: media.link };
  // A Meta não aceita legenda em áudio e figurinha.
  if (media.caption && !["audio", "sticker"].includes(media.type)) object.caption = media.caption;
  if (media.type === "document") object.filename = media.filename || media.caption || "documento";
  return {
    messaging_product: "whatsapp",
    recipient_type: "individual",
    to: metaRecipient(to),
    type: media.type,
    [media.type]: object,
  };
}

function metaErrorCode(body: Record<string, unknown>): number | null {
  const error = body.error;
  if (!error || typeof error !== "object") return null;
  const code = (error as Record<string, unknown>).code;
  return typeof code === "number" && Number.isFinite(code) ? code : null;
}

async function graphRequest(
  fetchImpl: FetchLike,
  config: MetaCloudConfig,
  path: string,
  init: { method: "GET" | "POST"; body?: unknown },
): Promise<Record<string, unknown>> {
  const version = config.graphVersion || META_GRAPH_DEFAULT_VERSION;
  let response: Response;
  try {
    response = await fetchProvider(
      fetchImpl,
      `${META_GRAPH_BASE_URL}/${version}/${path}`,
      {
        method: init.method,
        headers: {
          Authorization: `Bearer ${config.accessToken}`,
          "Content-Type": "application/json",
        },
        ...(init.body === undefined ? {} : { body: JSON.stringify(init.body) }),
      },
      config.timeoutMs ?? META_TIMEOUT_MS,
    );
  } catch (error) {
    if (error instanceof ProviderTransportError && error.kind === "timeout") {
      throw new MetaCloudProviderError(504, "timeout", "unknown", "meta_sem_resposta");
    }
    throw new MetaCloudProviderError(null, "unavailable", "retryable", "meta_inacessivel");
  }
  const body = (await response.json().catch(() => ({}))) as Record<string, unknown>;
  if (!response.ok || body.error) {
    throw classifyMetaFailure(response.ok ? 400 : response.status, metaErrorCode(body));
  }
  return body;
}

function sendResult(body: Record<string, unknown>): OfficialSendResult {
  const messages = Array.isArray(body.messages) ? body.messages : [];
  const first = (messages[0] ?? {}) as Record<string, unknown>;
  const contacts = Array.isArray(body.contacts) ? body.contacts : [];
  const contact = (contacts[0] ?? {}) as Record<string, unknown>;
  if (typeof first.id !== "string" || !first.id) {
    throw new MetaCloudProviderError(502, "unknown", "unknown", "meta_sem_id_da_mensagem");
  }
  return { messageId: first.id, waId: typeof contact.wa_id === "string" ? contact.wa_id : null };
}

function stringOrNull(value: unknown): string | null {
  return typeof value === "string" && value ? value : null;
}

/** Implementação real (Cloud API da Meta). */
export function createMetaCloudWhatsAppProvider(input: {
  config: MetaCloudConfig;
  retry?: RetryPolicy;
  runtime?: ProviderRuntime;
}): OfficialWhatsAppProvider {
  const { config } = input;
  if (!config.accessToken || !config.phoneNumberId) {
    throw new MetaCloudProviderError(null, "auth", "rejected", "numero_oficial_sem_configuracao");
  }
  const call = <T>(operation: string, attempt: (fetchImpl: FetchLike) => Promise<T>) =>
    callProvider({
      provider: "meta",
      operation,
      retry: input.retry ?? NO_RETRY,
      runtime: input.runtime,
      attempt,
      classify: (error) =>
        error instanceof MetaCloudProviderError
          ? {
              reasonCode: error.code,
              ...(error.status !== null ? { status: error.status } : {}),
              retryable: error.outcome === "retryable",
            }
          : { reasonCode: "meta_adaptador_inesperado", retryable: false },
    });
  const messagesPath = `${encodeURIComponent(config.phoneNumberId)}/messages`;

  return {
    sendText: (to, text, options) =>
      call("enviar_texto", async (fetchImpl) =>
        sendResult(
          await graphRequest(fetchImpl, config, messagesPath, {
            method: "POST",
            body: {
              messaging_product: "whatsapp",
              recipient_type: "individual",
              to: metaRecipient(to),
              type: "text",
              text: { preview_url: options?.previewUrl === true, body: text },
            },
          }),
        ),
      ),
    sendTemplate: (to, template) =>
      call("enviar_template", async (fetchImpl) =>
        sendResult(
          await graphRequest(fetchImpl, config, messagesPath, {
            method: "POST",
            body: buildTemplatePayload(to, template),
          }),
        ),
      ),
    sendMedia: (to, media) =>
      call("enviar_midia", async (fetchImpl) =>
        sendResult(
          await graphRequest(fetchImpl, config, messagesPath, {
            method: "POST",
            body: buildMediaPayload(to, media),
          }),
        ),
      ),
    markAsRead: (messageId) =>
      call("marcar_lida", async (fetchImpl) => {
        await graphRequest(fetchImpl, config, messagesPath, {
          method: "POST",
          body: { messaging_product: "whatsapp", status: "read", message_id: messageId },
        });
      }),
    getNumberStatus: () =>
      call("status_do_numero", async (fetchImpl) => {
        const body = await graphRequest(
          fetchImpl,
          config,
          `${encodeURIComponent(config.phoneNumberId)}?fields=display_phone_number,verified_name,quality_rating,messaging_limit_tier,name_status`,
          { method: "GET" },
        );
        return {
          displayPhoneNumber: stringOrNull(body.display_phone_number),
          verifiedName: stringOrNull(body.verified_name),
          qualityRating: stringOrNull(body.quality_rating),
          messagingLimitTier: stringOrNull(body.messaging_limit_tier),
          nameStatus: stringOrNull(body.name_status),
        };
      }),
  };
}

export type OfficialTemplate = {
  metaTemplateId: string | null;
  name: string;
  language: string;
  category: string;
  status: string;
  rejectedReason: string | null;
  bodyPreview: string | null;
  variablesCount: number;
};

/** Lê os templates da conta (WABA), todas as páginas. Só leitura. */
/** Linhas cruas de /message_templates da Meta no formato da Eva (também as vindas do Messaging Million). */
export function normalizeMetaTemplateRows(rows: unknown[]): OfficialTemplate[] {
  const templates: OfficialTemplate[] = [];
  for (const raw of rows) {
    const row = (raw ?? {}) as Record<string, unknown>;
    const components = Array.isArray(row.components) ? row.components : [];
    const bodyComponent = components.find(
      (component) =>
        component &&
        typeof component === "object" &&
        (component as { type?: unknown }).type === "BODY",
    ) as { text?: unknown } | undefined;
    const bodyText = typeof bodyComponent?.text === "string" ? bodyComponent.text : null;
    const variables = new Set(bodyText?.match(/\{\{\s*[\w]+\s*\}\}/g) ?? []);
    if (typeof row.name !== "string" || typeof row.language !== "string") continue;
    templates.push({
      metaTemplateId: stringOrNull(row.id),
      name: row.name,
      language: row.language,
      category: String(row.category ?? "UTILITY").toUpperCase(),
      status: String(row.status ?? "PENDING").toUpperCase(),
      rejectedReason: stringOrNull(row.rejected_reason),
      bodyPreview: bodyText ? bodyText.slice(0, 1024) : null,
      variablesCount: variables.size,
    });
  }
  return templates;
}

export async function listMetaTemplates(input: {
  accessToken: string;
  wabaId: string;
  graphVersion?: string;
  runtime?: ProviderRuntime;
  maxPages?: number;
}): Promise<OfficialTemplate[]> {
  const config: MetaCloudConfig = {
    accessToken: input.accessToken,
    phoneNumberId: input.wabaId,
    graphVersion: input.graphVersion,
  };
  const templates: OfficialTemplate[] = [];
  let after: string | null = null;
  for (let page = 0; page < (input.maxPages ?? 20); page += 1) {
    const query = `fields=id,name,language,status,category,components,rejected_reason&limit=100${after ? `&after=${encodeURIComponent(after)}` : ""}`;
    const body = await callProvider({
      provider: "meta",
      operation: "listar_templates",
      runtime: input.runtime,
      attempt: (fetchImpl) =>
        graphRequest(
          fetchImpl,
          config,
          `${encodeURIComponent(input.wabaId)}/message_templates?${query}`,
          {
            method: "GET",
          },
        ),
      classify: (error) =>
        error instanceof MetaCloudProviderError
          ? { reasonCode: error.code, retryable: false }
          : { reasonCode: "meta_adaptador_inesperado", retryable: false },
    });
    templates.push(...normalizeMetaTemplateRows(Array.isArray(body.data) ? body.data : []));
    const paging = (body.paging ?? {}) as { cursors?: { after?: unknown }; next?: unknown };
    after =
      typeof paging.next === "string" && typeof paging.cursors?.after === "string"
        ? paging.cursors.after
        : null;
    if (!after) break;
  }
  return templates;
}

/** Implementação falsa para testes e homologação: guarda o que foi enviado, sem rede. */
export type FakeOfficialWhatsAppProvider = OfficialWhatsAppProvider & {
  sent: Array<{ kind: "text" | "template" | "media"; to: string; payload: unknown }>;
  read: string[];
  /** Próximos envios falham com estes erros, em ordem. */
  failNext: (...errors: MetaCloudProviderError[]) => void;
};

export function createFakeOfficialWhatsAppProvider(): FakeOfficialWhatsAppProvider {
  const sent: FakeOfficialWhatsAppProvider["sent"] = [];
  const read: string[] = [];
  const queuedFailures: MetaCloudProviderError[] = [];
  const record = async (kind: "text" | "template" | "media", to: string, payload: unknown) => {
    const failure = queuedFailures.shift();
    if (failure) throw failure;
    sent.push({ kind, to: metaRecipient(to), payload });
    return { messageId: `wamid.fake-${sent.length}`, waId: metaRecipient(to) };
  };
  return {
    sent,
    read,
    failNext: (...errors) => {
      queuedFailures.push(...errors);
    },
    sendText: (to, text) => record("text", to, { text }),
    sendTemplate: (to, template) => record("template", to, buildTemplatePayload(to, template)),
    sendMedia: (to, media) => record("media", to, buildMediaPayload(to, media)),
    markAsRead: async (messageId) => {
      read.push(messageId);
    },
    getNumberStatus: async () => ({
      displayPhoneNumber: null,
      verifiedName: null,
      qualityRating: "GREEN",
      messagingLimitTier: null,
      nameStatus: null,
    }),
  };
}
