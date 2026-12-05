// Agente de IA de cardápio do MobiPedidos no WhatsApp (Trem 2, F5).
// Sem import remoto: é carregado pelos testes unitários e pelo runtime em pedidos-ai-runtime.ts.
// Atrás de EVA_PEDIDOS_AI_ENABLED + capabilities (o banco decide em `ai_context_for_device`).
//
// Assíncrono: a decisão (a IA assume ou não) é síncrona e barata (1 RPC); o turno da IA (LLM com
// tool calling, até alguns segundos) roda em `schedule` (EdgeRuntime.waitUntil no uazapi-webhook),
// para o webhook responder rápido. Sem `schedule`, o turno é aguardado. Turnos do mesmo contato
// são serializados em fila no isolate.
import { outputTokenBudget, resolveEconomyOpenAiModel } from "./openai-economy.ts";
import { cacheFriendlyMessages, extractUsage, promptCacheKey } from "./llm-economy.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export const AI_MAX_OUTPUT_TOKENS = 600;
export const AI_HISTORY_LIMIT = 12;
export const AI_HUMAN_MINUTES = 60;
export const AI_MENU_TTL_MS = 60_000;
export const AI_MAX_TOOL_ROUNDS = 5;
export const AI_NOT_UNDERSTOOD_MARKER = "[[NAO_ENTENDI]]";
export const AI_TEXT_ONLY_REPLY = "Por enquanto só consigo ler mensagens de texto 🙂";
export const AI_AUDIO_FAILED_REPLY =
  "Não consegui ouvir esse áudio. Pode escrever sua mensagem, por favor? 🙂";
export const AI_LLM_FAILED_REPLY =
  "Tive um probleminha para responder agora. Pode repetir sua mensagem?";
export const AI_PRICE_FALLBACK_REPLY =
  "Prefiro confirmar o valor exato no resumo do pedido. Me diga o que você quer pedir que eu monto para você.";
// Limites antes de chamar o modelo: por contato/hora, uso justo mensal e teto mensal de chamadas ao
// modelo da loja. Todos contados e decididos no banco (ai_contact_rate_hit, ai_model_call_claim).
export const AI_RATE_LIMIT_REPLY =
  "Recebi muitas mensagens suas em pouco tempo. Vamos continuar daqui a pouco? Se preferir, um atendente da loja pode ajudar. 🙂";
export const AI_FAIR_USE_HANDOFF =
  "O atendimento automático da loja atingiu o limite deste mês. Já chamei um atendente para continuar com você por aqui. 🙂";
export const AI_DEFAULT_HANDOFF =
  "Tudo bem! Já chamei um atendente da loja para continuar com você por aqui. 🙂";

// ---------------------------------------------------------------- tipos do banco

export type MenuOption = { id: string; name: string; price_cents: number };
export type MenuGroup = {
  id: string;
  name: string;
  min?: number;
  max?: number;
  required?: boolean;
  options: MenuOption[];
};
export type MenuItem = {
  id: string;
  name: string;
  category?: string;
  description?: string;
  price_cents: number;
  available?: boolean;
  groups?: MenuGroup[];
};
export type MenuZone = {
  id: string;
  name: string;
  fee_cents: number;
  postal_code_prefixes?: string[];
};
export type MenuStore = {
  open_now?: boolean;
  accepting_orders?: boolean;
  hours?: unknown;
  min_order_cents?: number;
  payment_methods?: string[];
  delivery_enabled?: boolean;
  pickup_enabled?: boolean;
};
export type CompactMenu = {
  etag: string;
  menu_version_id: string;
  store: MenuStore;
  zones: MenuZone[];
  items: MenuItem[];
};

export type AiSettings = {
  tone?: string;
  greeting?: string | null;
  handoff_message?: string | null;
  upsell_enabled?: boolean;
};

export type AiContext = {
  restaurant_id: string;
  empresa_id: string | null;
  slug: string | null;
  ai_enabled: boolean;
  audio_enabled: boolean;
  settings: AiSettings;
  conversation: { mode?: string; human_until?: string | null; cart?: unknown } | null;
  /** ai_context_for_device.usage: pedidos IA do mês corrente (fuso da loja). */
  usage: { ai_orders_month: number; fair_use_limit: number | null } | null;
};

export type AudioInput = {
  messageId: string;
  mimeType: string;
  byteLength?: number;
  seconds?: number;
};

export type AiTurnInput = {
  deviceId: string;
  phone: string;
  text: string;
  contactName?: string | null;
  messageId?: string | null;
  audio?: AudioInput | null;
};

export type LlmReply =
  | {
      ok: true;
      data: { choices?: Array<{ message?: Record<string, unknown> }>; usage?: unknown };
      model: string;
      latencyMs: number;
    }
  | { ok: false; status: number };

export type AiUsageEvent = {
  empresaId: string | null;
  deviceId: string;
  model: string;
  inputTokens: number;
  cachedInputTokens: number;
  outputTokens: number;
  latencyMs: number;
  outcome: "ok" | "error" | "empty";
};

export interface AiDeps {
  service: RpcClient;
  reply: (text: string) => Promise<void>;
  llm: (body: Record<string, unknown>) => Promise<LlmReply>;
  recordUsage?: (event: AiUsageEvent) => Promise<void>;
  transcribe?: (
    audio: AudioInput,
    scope: { empresaId: string | null; deviceId: string },
  ) => Promise<{ text: string; seconds: number } | null>;
  schedule?: (task: Promise<unknown>) => void;
  now?: () => number;
  menuCache?: Map<string, { menu: CompactMenu; at: number }>;
  log?: (event: Record<string, unknown>) => void;
}

// ---------------------------------------------------------------- utilidades

const isObject = (v: unknown): v is Record<string, unknown> =>
  !!v && typeof v === "object" && !Array.isArray(v);
const firstRow = (data: unknown): unknown => (Array.isArray(data) ? data[0] : data);
const str = (v: unknown): string | null => (typeof v === "string" && v.trim() ? v.trim() : null);

export function formatBRL(cents: number): string {
  const n = Math.round(Number(cents) || 0);
  const abs = Math.abs(n);
  const reais = Math.floor(abs / 100)
    .toString()
    .replace(/\B(?=(\d{3})+(?!\d))/g, ".");
  return `${n < 0 ? "-" : ""}R$ ${reais},${String(abs % 100).padStart(2, "0")}`;
}

function fold(s: string): string {
  return s.normalize("NFD").replace(/[̀-ͯ]/g, "").toLowerCase().trim();
}

/** Valores `R$ x,yy` encontrados no texto, em centavos. */
export function extractPricesCents(text: string): number[] {
  const out: number[] = [];
  for (const m of text.matchAll(/R\$\s*(\d{1,3}(?:\.\d{3})+|\d+)(?:,(\d{1,2}))?/g)) {
    const reais = Number(m[1].replace(/\./g, ""));
    const cents = m[2] ? Number(m[2].padEnd(2, "0")) : 0;
    out.push(reais * 100 + cents);
  }
  return out;
}

export function findUnverifiedPrices(text: string, allowed: Set<number>): number[] {
  return extractPricesCents(text).filter((c) => !allowed.has(c));
}

// ---------------------------------------------------------------- estado da conversa

type DraftItem = {
  product_id: string;
  quantity: number;
  option_ids: string[];
  notes?: string;
};
type DraftArgs = {
  itens: DraftItem[];
  tipo: "pickup" | "delivery";
  endereco?: Record<string, unknown> | null;
  pagamento: string;
  zona_id?: string | null;
  troco_para?: number | null;
  observacoes?: string | null;
};
type Draft = {
  args: DraftArgs;
  menu_version_id: string;
  amounts: { subtotal_cents: number; delivery_fee_cents: number; total_cents: number };
  line_totals_cents: number[];
  summary: string;
  quoted_turn: number;
};
type LastOrder = { order_number: string | number | null; tracking_url: string | null; at: string };
export type AiState = {
  v: 1;
  turn: number;
  fails: number;
  history: Array<{ r: "u" | "a"; t: string }>;
  draft: Draft | null;
  last_order: LastOrder | null;
};

export function emptyState(): AiState {
  return { v: 1, turn: 0, fails: 0, history: [], draft: null, last_order: null };
}

export function parseState(raw: unknown): AiState {
  if (!isObject(raw) || raw.v !== 1) return emptyState();
  const history = Array.isArray(raw.history)
    ? raw.history
        .filter(
          (h): h is { r: "u" | "a"; t: string } =>
            isObject(h) && (h.r === "u" || h.r === "a") && typeof h.t === "string",
        )
        .slice(-AI_HISTORY_LIMIT)
    : [];
  return {
    v: 1,
    turn: Number.isFinite(raw.turn) ? Number(raw.turn) : 0,
    fails: Number.isFinite(raw.fails) ? Number(raw.fails) : 0,
    history,
    draft: isObject(raw.draft) ? (raw.draft as unknown as Draft) : null,
    last_order: isObject(raw.last_order) ? (raw.last_order as unknown as LastOrder) : null,
  };
}

// ---------------------------------------------------------------- contexto e decisão

export async function loadAiContext(
  service: RpcClient,
  deviceId: string,
  phone: string,
): Promise<AiContext | null> {
  try {
    const r = await service.rpc("ai_context_for_device", {
      p_device_id: deviceId,
      p_phone_e164: phone,
    });
    if (r.error) return null;
    const row = firstRow(r.data);
    if (!isObject(row) || typeof row.restaurant_id !== "string") return null;
    return {
      restaurant_id: row.restaurant_id,
      empresa_id: str(row.empresa_id),
      slug: str(row.slug),
      ai_enabled: row.ai_enabled === true,
      audio_enabled: row.audio_enabled === true,
      settings: isObject(row.settings) ? (row.settings as AiSettings) : {},
      conversation: isObject(row.conversation)
        ? (row.conversation as AiContext["conversation"])
        : null,
      usage: isObject(row.usage)
        ? {
            ai_orders_month: Number(row.usage.ai_orders_month) || 0,
            fair_use_limit:
              row.usage.fair_use_limit != null && Number.isFinite(Number(row.usage.fair_use_limit))
                ? Number(row.usage.fair_use_limit)
                : null,
          }
        : null,
    };
  } catch {
    return null;
  }
}

/** off = Trem 1 segue igual; human = a IA fica calada; ai = o agente responde. */
export function decideAi(ctx: AiContext | null, nowMs: number): "off" | "human" | "ai" {
  if (!ctx || !ctx.ai_enabled) return "off";
  const conv = ctx.conversation;
  if (conv?.mode === "human") {
    const until = conv.human_until ? Date.parse(conv.human_until) : NaN;
    if (!Number.isFinite(until) || until > nowMs) return "human";
  }
  return "ai";
}

// ---------------------------------------------------------------- cardápio (cache por etag)

function parseMenu(raw: unknown): CompactMenu | null {
  const row = firstRow(raw);
  if (!isObject(row) || typeof row.menu_version_id !== "string") return null;
  return {
    etag: str(row.etag) ?? row.menu_version_id,
    menu_version_id: row.menu_version_id,
    store: isObject(row.store) ? (row.store as MenuStore) : {},
    zones: Array.isArray(row.zones) ? (row.zones as MenuZone[]) : [],
    items: Array.isArray(row.items)
      ? (row.items as MenuItem[]).filter((i) => i.available !== false)
      : [],
  };
}

const defaultMenuCache = new Map<string, { menu: CompactMenu; at: number }>();

export async function getMenu(
  deps: AiDeps,
  restaurantId: string,
  force = false,
): Promise<CompactMenu | null> {
  const cache = deps.menuCache ?? defaultMenuCache;
  const now = (deps.now ?? Date.now)();
  const hit = cache.get(restaurantId);
  if (!force && hit && now - hit.at < AI_MENU_TTL_MS) return hit.menu;
  try {
    const r = await deps.service.rpc("ai_menu_compact", { p_restaurant_id: restaurantId });
    if (r.error) return hit?.menu ?? null;
    const menu = parseMenu(r.data);
    if (!menu) return hit?.menu ?? null;
    cache.set(restaurantId, { menu, at: now });
    return menu;
  } catch {
    return hit?.menu ?? null;
  }
}

// ---------------------------------------------------------------- prompt

const TONES: Record<string, string> = {
  amigavel: "Tom amigável e acolhedor, com no máximo um emoji por mensagem.",
  direto: "Tom direto e objetivo, frases curtas, sem emoji.",
  formal: "Tom formal e educado, tratando o cliente por 'o senhor' ou 'a senhora' quando souber.",
};

const stablePromptMemo = new Map<string, string>();

/**
 * Prefixo fixo do prompt (persona + regras + cardápio compacto). O texto é memoizado por
 * etag + configurações, então é byte a byte igual entre turnos: a OpenAI reaproveita o cache.
 * Estado que muda (aberta/fechada, hora, carrinho) fica no bloco dinâmico, depois do histórico.
 */
export function buildStablePrompt(settings: AiSettings, menu: CompactMenu): string {
  const tone = TONES[settings.tone ?? "amigavel"] ?? TONES.amigavel;
  const key = [
    menu.etag,
    settings.tone ?? "",
    settings.greeting ?? "",
    settings.upsell_enabled === false ? "0" : "1",
  ].join("|");
  const memo = stablePromptMemo.get(key);
  if (memo) return memo;
  const compact = {
    store: {
      hours: menu.store.hours ?? null,
      min_order_cents: menu.store.min_order_cents ?? 0,
      payment_methods: menu.store.payment_methods ?? [],
      delivery_enabled: menu.store.delivery_enabled !== false,
      pickup_enabled: menu.store.pickup_enabled !== false,
    },
    zones: menu.zones,
    items: menu.items,
  };
  const text = [
    "Você é o atendente virtual de uma loja de delivery, no WhatsApp. Fale sempre em português do Brasil, com mensagens curtas.",
    tone,
    settings.greeting
      ? `Na primeira mensagem da conversa, comece com esta saudação: ${settings.greeting}`
      : "",
    settings.upsell_enabled === false
      ? "Não faça sugestões de venda adicional."
      : "Você pode sugerir UMA vez um complemento (bebida, sobremesa) quando fizer sentido, sem insistir.",
    "REGRAS OBRIGATÓRIAS:",
    "1. Nunca cite preço que não esteja no CARDÁPIO abaixo ou que não tenha vindo de uma ferramenta (montar_carrinho). Nunca calcule total sozinho: use o total devolvido por montar_carrinho.",
    "2. Use somente IDs (product_id, option_ids, zona_id) que existem no CARDÁPIO. Nunca invente item, opção ou preço.",
    "3. Para montar o pedido, chame montar_carrinho. Depois mostre ao cliente o campo `resumo` devolvido, exatamente como veio, e pergunte 'Confirma o pedido?'.",
    "4. Só chame confirmar_pedido depois que o cliente responder um 'sim' explícito ao resumo, em uma mensagem posterior. Se ele mudar algo, chame montar_carrinho de novo.",
    "5. Entrega: precisa de CEP, rua, número, bairro, cidade e UF. Retirada: não precisa de endereço. Pagamento: dinheiro (pergunte se precisa de troco e informe em troco_para), cartão de crédito ou débito na entrega, ou Pix, conforme payment_methods da loja.",
    "6. Se a loja estiver fechada (veja o bloco ESTADO ATUAL), avise o horário de funcionamento e não monte nem confirme pedido.",
    "7. Assunto fora da loja (política, piada, programação etc.): recuse com educação em uma frase e volte ao pedido.",
    "8. Se o cliente pedir para falar com uma pessoa, ou se você não conseguir ajudar, chame chamar_humano.",
    `9. Se você NÃO entendeu o que o cliente quer, peça para ele explicar de outro jeito e comece a resposta com ${AI_NOT_UNDERSTOOD_MARKER}.`,
    "10. Para saber do pedido já feito, use status_pedido. Para detalhar uma categoria, use ver_cardapio.",
    "CARDÁPIO (preços em centavos; só itens disponíveis):",
    JSON.stringify(compact),
  ]
    .filter(Boolean)
    .join("\n");
  if (stablePromptMemo.size > 200) stablePromptMemo.clear();
  stablePromptMemo.set(key, text);
  return text;
}

function dynamicPrompt(menu: CompactMenu, state: AiState, nowMs: number): string {
  const open = menu.store.open_now !== false && menu.store.accepting_orders !== false;
  let when = "";
  try {
    when = new Intl.DateTimeFormat("pt-BR", {
      timeZone: "America/Sao_Paulo",
      weekday: "long",
      hour: "2-digit",
      minute: "2-digit",
    }).format(new Date(nowMs));
  } catch {
    when = new Date(nowMs).toISOString();
  }
  const lines = [
    "ESTADO ATUAL:",
    `Agora: ${when} (horário de Brasília).`,
    `Loja: ${open ? "ABERTA, aceitando pedidos" : "FECHADA no momento: não monte nem confirme pedidos"}.`,
  ];
  if (state.draft) {
    lines.push(
      `Há um resumo de pedido já montado, aguardando confirmação do cliente (total ${formatBRL(state.draft.amounts.total_cents)}).`,
    );
  } else {
    lines.push("Não há pedido montado ainda.");
  }
  return lines.join("\n");
}

// ---------------------------------------------------------------- ferramentas

export const AI_TOOLS = [
  {
    type: "function",
    function: {
      name: "ver_cardapio",
      description:
        "Lista as categorias do cardápio ou detalha os itens de uma categoria (ou busca por nome).",
      parameters: {
        type: "object",
        properties: { categoria: { type: "string", description: "Categoria ou termo de busca." } },
      },
    },
  },
  {
    type: "function",
    function: {
      name: "montar_carrinho",
      description:
        "Monta o carrinho e calcula o total no servidor. Devolve `resumo` para mostrar ao cliente.",
      parameters: {
        type: "object",
        required: ["itens", "tipo", "pagamento"],
        properties: {
          itens: {
            type: "array",
            items: {
              type: "object",
              required: ["product_id", "quantity"],
              properties: {
                product_id: { type: "string" },
                quantity: { type: "integer", minimum: 1, maximum: 50 },
                option_ids: { type: "array", items: { type: "string" } },
                notes: { type: "string" },
              },
            },
          },
          tipo: { type: "string", enum: ["pickup", "delivery"] },
          endereco: {
            type: "object",
            properties: {
              cep: { type: "string" },
              rua: { type: "string" },
              numero: { type: "string" },
              complemento: { type: "string" },
              bairro: { type: "string" },
              cidade: { type: "string" },
              uf: { type: "string" },
            },
          },
          pagamento: {
            type: "string",
            enum: ["dinheiro", "cartao_credito", "cartao_debito", "pix"],
          },
          troco_para: { type: "number", description: "Em reais, só para dinheiro." },
          zona_id: { type: "string" },
          observacoes: { type: "string" },
        },
      },
    },
  },
  {
    type: "function",
    function: {
      name: "confirmar_pedido",
      description:
        "Cria o pedido. Só depois do 'sim' explícito do cliente ao resumo, em mensagem posterior.",
      parameters: { type: "object", properties: {} },
    },
  },
  {
    type: "function",
    function: {
      name: "status_pedido",
      description: "Último pedido deste contato.",
      parameters: { type: "object", properties: {} },
    },
  },
  {
    type: "function",
    function: {
      name: "chamar_humano",
      description: "Passa a conversa para um atendente humano.",
      parameters: {
        type: "object",
        required: ["motivo"],
        properties: { motivo: { type: "string" } },
      },
    },
  },
] as const;

const PAYMENT_MAP: Record<string, string> = {
  dinheiro: "cash",
  cartao_credito: "credit_card",
  cartao_debito: "debit_card",
  pix: "pix",
};

type ToolEnv = {
  deps: AiDeps;
  ctx: AiContext;
  input: AiTurnInput;
  state: AiState;
  menu: CompactMenu;
  nowMs: number;
  handoff: boolean;
  /** O banco recusou a chamada ao modelo: teto mensal de chamadas da loja atingido. */
  modelLimit?: boolean;
};

function rpcErrorCode(error: { message?: string; code?: string } | null): string | null {
  if (!error) return null;
  const m = /MP-ORDER-(\d{3})-([A-Z_]+)/.exec(`${error.message ?? ""} ${error.code ?? ""}`);
  return m ? `${m[1]}-${m[2]}` : "RPC";
}

const ERROR_PT: Record<string, string> = {
  "422-STORE_CLOSED": "A loja está fechada no momento.",
  "422-UNAVAILABLE": "Um dos itens está indisponível.",
  "422-MIN_ORDER": "O pedido não atinge o valor mínimo da loja.",
  "422-DELIVERY_ZONE": "Não entregamos nesse endereço.",
  "422-MODIFIERS": "As opções escolhidas não são válidas para o item.",
  "400-PAYLOAD": "Algum dado do pedido está incompleto ou inválido.",
  "402-ENTITLEMENT": "A loja não está recebendo pedidos por aqui agora.",
};

function digits(s: unknown): string {
  return String(s ?? "").replace(/\D/g, "");
}

function pickZone(menu: CompactMenu, args: DraftArgs): MenuZone | null {
  if (args.zona_id) return menu.zones.find((z) => z.id === args.zona_id) ?? null;
  const cep = digits(args.endereco?.cep);
  const byPrefix = menu.zones.find((z) =>
    (z.postal_code_prefixes ?? []).some((p) => digits(p) && cep.startsWith(digits(p))),
  );
  if (byPrefix) return byPrefix;
  const open = menu.zones.filter((z) => !(z.postal_code_prefixes ?? []).length);
  return open.length === 1 ? open[0] : null;
}

type BuildResult =
  | { ok: true; payload: Record<string, unknown>; lineTotals: number[]; zone: MenuZone | null }
  | { ok: false; erro: string };

/** Valida os IDs contra o cardápio em memória e monta o payload do core. Não calcula total. */
function buildPayload(env: ToolEnv, menu: CompactMenu, args: DraftArgs): BuildResult {
  if (!Array.isArray(args.itens) || args.itens.length === 0)
    return { ok: false, erro: "Nenhum item informado." };
  const byId = new Map(menu.items.map((i) => [i.id, i]));
  const lineTotals: number[] = [];
  const items: Record<string, unknown>[] = [];
  for (const it of args.itens) {
    const product = byId.get(String(it.product_id));
    if (!product)
      return {
        ok: false,
        erro: `Item ${it.product_id} não existe no cardápio ou está indisponível. Use ver_cardapio.`,
      };
    const qty = Number(it.quantity);
    if (!Number.isInteger(qty) || qty < 1 || qty > 50)
      return { ok: false, erro: "Quantidade inválida (1 a 50)." };
    const optionIds = Array.isArray(it.option_ids) ? it.option_ids.map(String) : [];
    const known = new Map<string, MenuOption>();
    for (const g of product.groups ?? []) for (const o of g.options) known.set(o.id, o);
    let optionsCents = 0;
    for (const id of optionIds) {
      const o = known.get(id);
      if (!o)
        return { ok: false, erro: `Opção ${id} não pertence a ${product.name}. Use ver_cardapio.` };
      optionsCents += o.price_cents;
    }
    lineTotals.push((product.price_cents + optionsCents) * qty);
    items.push({
      product_id: product.id,
      quantity: qty,
      modifiers: optionIds.map((id) => ({ modifier_option_id: id })),
      ...(it.notes ? { notes: String(it.notes).slice(0, 500) } : {}),
    });
  }
  const method = PAYMENT_MAP[args.pagamento];
  if (!method) return { ok: false, erro: "Forma de pagamento inválida." };
  const accepted = menu.store.payment_methods ?? [];
  if (accepted.length && !accepted.includes(method))
    return { ok: false, erro: `A loja não aceita essa forma. Aceita: ${accepted.join(", ")}.` };
  if (args.tipo !== "pickup" && args.tipo !== "delivery")
    return { ok: false, erro: "Tipo deve ser pickup ou delivery." };
  if (args.tipo === "pickup" && menu.store.pickup_enabled === false)
    return { ok: false, erro: "A loja não faz retirada." };

  const noteParts: string[] = [];
  if (args.observacoes) noteParts.push(String(args.observacoes));
  if (args.pagamento === "dinheiro" && Number(args.troco_para) > 0) {
    noteParts.push(`Troco para ${formatBRL(Math.round(Number(args.troco_para) * 100))}`);
  }
  const payload: Record<string, unknown> = {
    order_type: args.tipo,
    payment_method: method,
    menu_version_id: menu.menu_version_id,
    consumer: {
      name: (env.input.contactName?.trim() || "Cliente WhatsApp").slice(0, 160),
      phone: env.input.phone,
    },
    items,
    ...(noteParts.length ? { notes: noteParts.join(" | ").slice(0, 500) } : {}),
  };
  let zone: MenuZone | null = null;
  if (args.tipo === "delivery") {
    if (menu.store.delivery_enabled === false)
      return { ok: false, erro: "A loja não faz entrega. Ofereça retirada." };
    const e = args.endereco ?? {};
    const missing = ["cep", "rua", "numero", "bairro", "cidade", "uf"].filter(
      (k) => !str(e[k]) && typeof e[k] !== "number",
    );
    if (missing.length) return { ok: false, erro: `Falta o endereço: ${missing.join(", ")}.` };
    zone = pickZone(menu, args);
    if (!zone)
      return { ok: false, erro: "Não encontrei zona de entrega para esse CEP. Ofereça retirada." };
    const cep = digits(e.cep);
    payload.delivery = {
      zone_id: zone.id,
      address: {
        postal_code: cep.length === 8 ? `${cep.slice(0, 5)}-${cep.slice(5)}` : String(e.cep),
        street: String(e.rua),
        number: String(e.numero),
        ...(str(e.complemento) ? { complement: String(e.complemento) } : {}),
        neighborhood: String(e.bairro),
        city: String(e.cidade),
        state: String(e.uf).toUpperCase(),
      },
    };
  }
  return { ok: true, payload, lineTotals, zone };
}

type QuoteOutcome =
  | { ok: true; amounts: Draft["amounts"] }
  | { ok: false; code: string; message: string };

async function callQuote(
  env: ToolEnv,
  payload: Record<string, unknown>,
): Promise<QuoteOutcome | "menu_version"> {
  const r = await env.deps.service.rpc("ai_quote", {
    p_restaurant_id: env.ctx.restaurant_id,
    p_payload: payload,
  });
  const code = rpcErrorCode(r.error);
  if (code === "409-MENU_VERSION") return "menu_version";
  if (r.error)
    return {
      ok: false,
      code: code ?? "RPC",
      message: ERROR_PT[code ?? ""] ?? "Não consegui calcular o pedido agora.",
    };
  const row = firstRow(r.data);
  if (!isObject(row))
    return { ok: false, code: "RPC", message: "Não consegui calcular o pedido agora." };
  if (row.ok !== true) {
    const errors = Array.isArray(row.errors) ? row.errors.filter(isObject) : [];
    if (errors.some((e) => String(e.code ?? "").includes("MENU_VERSION"))) return "menu_version";
    const first = errors[0];
    return {
      ok: false,
      code: String(first?.code ?? "invalid"),
      message: String(first?.message_pt ?? "O pedido não pôde ser calculado."),
    };
  }
  const a = isObject(row.amounts) ? row.amounts : {};
  const total = Number(a.total_cents);
  if (!Number.isFinite(total)) return { ok: false, code: "RPC", message: "Total indisponível." };
  return {
    ok: true,
    amounts: {
      subtotal_cents: Number(a.subtotal_cents) || 0,
      delivery_fee_cents: Number(a.delivery_fee_cents) || 0,
      total_cents: total,
    },
  };
}

function buildSummary(
  menu: CompactMenu,
  args: DraftArgs,
  amounts: Draft["amounts"],
  lineTotals: number[],
): string {
  const byId = new Map(menu.items.map((i) => [i.id, i]));
  const lines = args.itens.map((it, idx) => {
    const p = byId.get(it.product_id);
    const opts: string[] = [];
    for (const g of p?.groups ?? [])
      for (const o of g.options) if ((it.option_ids ?? []).includes(o.id)) opts.push(o.name);
    return `${it.quantity}x ${p?.name ?? "Item"}${opts.length ? ` (${opts.join(", ")})` : ""}: ${formatBRL(lineTotals[idx] ?? 0)}`;
  });
  const out = ["*Resumo do pedido*", ...lines, `Subtotal: ${formatBRL(amounts.subtotal_cents)}`];
  if (args.tipo === "delivery") out.push(`Entrega: ${formatBRL(amounts.delivery_fee_cents)}`);
  out.push(`*Total: ${formatBRL(amounts.total_cents)}*`);
  const payLabel: Record<string, string> = {
    dinheiro: "Dinheiro",
    cartao_credito: "Cartão de crédito na entrega",
    cartao_debito: "Cartão de débito na entrega",
    pix: "Pix",
  };
  out.push(`Pagamento: ${payLabel[args.pagamento] ?? args.pagamento}`);
  if (args.pagamento === "dinheiro" && Number(args.troco_para) > 0)
    out.push(`Troco para ${formatBRL(Math.round(Number(args.troco_para) * 100))}`);
  if (args.tipo === "delivery" && args.endereco) {
    const e = args.endereco;
    out.push(`Entrega em: ${e.rua}, ${e.numero} - ${e.bairro}, ${e.cidade}/${e.uf}`);
  } else {
    out.push("Retirada na loja");
  }
  return out.join("\n");
}

function toolVerCardapio(env: ToolEnv, args: Record<string, unknown>) {
  const term = str(args.categoria);
  const items = env.menu.items;
  if (!term) {
    const counts = new Map<string, number>();
    for (const i of items) {
      const c = i.category ?? "Outros";
      counts.set(c, (counts.get(c) ?? 0) + 1);
    }
    return { categorias: [...counts].map(([nome, itens]) => ({ nome, itens })) };
  }
  const t = fold(term);
  let found = items.filter((i) => fold(i.category ?? "").includes(t));
  if (!found.length) found = items.filter((i) => fold(i.name).includes(t));
  if (!found.length)
    return { itens: [], aviso: "Nada encontrado. Chame sem categoria para listar." };
  return {
    itens: found.slice(0, 25).map((i) => ({
      product_id: i.id,
      nome: i.name,
      categoria: i.category,
      descricao: i.description,
      preco: formatBRL(i.price_cents),
      grupos: (i.groups ?? []).map((g) => ({
        nome: g.name,
        min: g.min,
        max: g.max,
        obrigatorio: g.required === true,
        opcoes: g.options.map((o) => ({
          option_id: o.id,
          nome: o.name,
          preco: o.price_cents ? `+${formatBRL(o.price_cents)}` : "incluso",
        })),
      })),
    })),
  };
}

function storeClosed(menu: CompactMenu): boolean {
  return menu.store.open_now === false || menu.store.accepting_orders === false;
}

async function toolMontarCarrinho(env: ToolEnv, raw: Record<string, unknown>) {
  if (storeClosed(env.menu))
    return { ok: false, erro: "Loja fechada no momento. Informe o horário e não monte pedido." };
  const args: DraftArgs = {
    itens: (Array.isArray(raw.itens) ? raw.itens : []).filter(isObject).map((i) => ({
      product_id: String(i.product_id ?? ""),
      quantity: Number(i.quantity),
      option_ids: Array.isArray(i.option_ids) ? i.option_ids.map(String) : [],
      notes: str(i.notes) ?? undefined,
    })),
    tipo: raw.tipo as DraftArgs["tipo"],
    endereco: isObject(raw.endereco) ? raw.endereco : null,
    pagamento: String(raw.pagamento ?? ""),
    zona_id: str(raw.zona_id),
    troco_para: typeof raw.troco_para === "number" ? raw.troco_para : null,
    observacoes: str(raw.observacoes),
  };
  let menu = env.menu;
  let refreshed = false;
  for (let attempt = 0; attempt < 2; attempt++) {
    const built = buildPayload(env, menu, args);
    if (!built.ok) return { ok: false, erro: built.erro };
    const q = await callQuote(env, built.payload);
    if (q === "menu_version") {
      // 409-MENU_VERSION: o cardápio mudou. Busca de novo e refaz a cotação (uma vez).
      if (refreshed) break;
      const fresh = await getMenu(env.deps, env.ctx.restaurant_id, true);
      if (!fresh) break;
      menu = fresh;
      env.menu = fresh;
      refreshed = true;
      continue;
    }
    if (!q.ok) return { ok: false, erro: q.message, codigo: q.code };
    const summary = buildSummary(menu, args, q.amounts, built.lineTotals);
    env.state.draft = {
      args,
      menu_version_id: menu.menu_version_id,
      amounts: q.amounts,
      line_totals_cents: built.lineTotals,
      summary,
      quoted_turn: env.state.turn,
    };
    return {
      ok: true,
      total: formatBRL(q.amounts.total_cents),
      resumo: `${summary}\n\nConfirma o pedido?`,
      cardapio_atualizado: refreshed,
    };
  }
  return { ok: false, erro: "O cardápio mudou e não consegui refazer o cálculo. Tente de novo." };
}

async function toolConfirmarPedido(env: ToolEnv) {
  const draft = env.state.draft;
  if (!draft) return { ok: false, erro: "Não há pedido montado. Use montar_carrinho antes." };
  if (storeClosed(env.menu))
    return { ok: false, erro: "Loja fechada no momento. Não é possível criar o pedido." };
  // O "sim" tem de vir numa mensagem posterior à que mostrou o resumo.
  if (draft.quoted_turn >= env.state.turn)
    return {
      ok: false,
      erro: "O cliente ainda não confirmou. Mostre o resumo e espere o 'sim' dele.",
    };
  let menu = env.menu;
  let built = buildPayload(env, menu, draft.args);
  if (!built.ok) return { ok: false, erro: built.erro };
  const expectedTotal = draft.amounts.total_cents;
  const key = `wa:${env.input.deviceId}:${env.input.messageId ?? env.nowMs}`;

  for (let attempt = 0; attempt < 2; attempt++) {
    const r = await env.deps.service.rpc("ai_create_order", {
      p_restaurant_id: env.ctx.restaurant_id,
      p_idempotency_key: key,
      p_payload: built.payload,
      p_phone_e164: env.input.phone,
    });
    const code = rpcErrorCode(r.error);
    if (code === "409-MENU_VERSION" && attempt === 0) {
      const fresh = await getMenu(env.deps, env.ctx.restaurant_id, true);
      if (!fresh) return { ok: false, erro: "Não consegui atualizar o cardápio. Tente de novo." };
      menu = fresh;
      env.menu = fresh;
      built = buildPayload(env, menu, draft.args);
      if (!built.ok) {
        env.state.draft = null;
        return { ok: false, erro: `O cardápio mudou: ${built.erro}` };
      }
      const q = await callQuote(env, built.payload);
      if (q === "menu_version" || !q.ok) {
        return { ok: false, erro: "O cardápio mudou e não consegui refazer o cálculo." };
      }
      if (q.amounts.total_cents !== expectedTotal) {
        // O valor mudou: o cliente precisa confirmar de novo com o total novo.
        const summary = buildSummary(menu, draft.args, q.amounts, built.lineTotals);
        env.state.draft = {
          ...draft,
          menu_version_id: menu.menu_version_id,
          amounts: q.amounts,
          line_totals_cents: built.lineTotals,
          summary,
          quoted_turn: env.state.turn,
        };
        return {
          ok: false,
          erro: "O cardápio foi atualizado e o total mudou. Mostre o novo resumo e peça nova confirmação.",
          resumo: `${summary}\n\nConfirma o pedido?`,
        };
      }
      continue;
    }
    if (r.error) {
      return {
        ok: false,
        erro: ERROR_PT[code ?? ""] ?? "Não consegui criar o pedido agora.",
        codigo: code,
      };
    }
    const receipt = firstRow(r.data);
    if (!isObject(receipt)) return { ok: false, erro: "Não consegui criar o pedido agora." };
    const trackingUrl = str(receipt.tracking_url);
    const number = (receipt.order_number as string | number | null) ?? null;
    env.state.last_order = {
      order_number: number,
      tracking_url: trackingUrl,
      at: new Date(env.nowMs).toISOString(),
    };
    env.state.draft = null;
    const pix = draft.args.pagamento === "pix";
    return {
      ok: true,
      numero: number,
      link_acompanhamento: trackingUrl,
      pix: pix ? "Pague o Pix pelo link de acompanhamento do pedido." : undefined,
      instrucao: "Informe o número e o link ao cliente.",
    };
  }
  return { ok: false, erro: "Não consegui criar o pedido agora." };
}

function toolStatusPedido(env: ToolEnv) {
  const last = env.state.last_order;
  if (!last)
    return { ok: true, pedido: null, aviso: "Este contato ainda não fez pedido por aqui." };
  return {
    ok: true,
    pedido: {
      numero: last.order_number,
      link_acompanhamento: last.tracking_url,
      feito_em: last.at,
    },
    instrucao: "O andamento em tempo real está no link de acompanhamento.",
  };
}

function toolChamarHumano(env: ToolEnv, args: Record<string, unknown>) {
  env.handoff = true;
  env.deps.log?.({ at: "pedidos_ai", event: "handoff", reason: str(args.motivo)?.slice(0, 80) });
  return { ok: true };
}

async function runTool(env: ToolEnv, name: string, args: Record<string, unknown>) {
  switch (name) {
    case "ver_cardapio":
      return toolVerCardapio(env, args);
    case "montar_carrinho":
      return await toolMontarCarrinho(env, args);
    case "confirmar_pedido":
      return await toolConfirmarPedido(env);
    case "status_pedido":
      return toolStatusPedido(env);
    case "chamar_humano":
      return toolChamarHumano(env, args);
    default:
      return { ok: false, erro: "Ferramenta desconhecida." };
  }
}

function allowedPrices(menu: CompactMenu, state: AiState): Set<number> {
  const s = new Set<number>([menu.store.min_order_cents ?? 0]);
  for (const i of menu.items) {
    s.add(i.price_cents);
    for (const g of i.groups ?? []) for (const o of g.options) s.add(o.price_cents);
  }
  for (const z of menu.zones) s.add(z.fee_cents);
  if (state.draft) {
    s.add(state.draft.amounts.subtotal_cents);
    s.add(state.draft.amounts.delivery_fee_cents);
    s.add(state.draft.amounts.total_cents);
    for (const l of state.draft.line_totals_cents) s.add(l);
    const t = Number(state.draft.args.troco_para);
    if (t > 0) s.add(Math.round(t * 100));
  }
  return s;
}

// ---------------------------------------------------------------- turno

type Message = Record<string, unknown>;

async function runLlmLoop(
  env: ToolEnv,
  baseMessages: Message[],
  cacheKey: string,
): Promise<string | null> {
  const model = resolveEconomyOpenAiModel(null);
  const messages = [...baseMessages];
  let priceRetried = false;
  for (let round = 0; round < AI_MAX_TOOL_ROUNDS + 1; round++) {
    const body: Record<string, unknown> = {
      model,
      messages,
      tools: AI_TOOLS,
      tool_choice: "auto",
      // 600 tokens visíveis; os modelos de raciocínio ganham a folga padrão da EVA.
      max_tokens: outputTokenBudget(model, AI_MAX_OUTPUT_TOKENS),
      temperature: 0.3,
      prompt_cache_key: cacheKey,
      stream: false,
    };
    // Cada chamada ao modelo passa antes pelo teto mensal da loja, contado no banco.
    const claim = await claimModelCall(env.deps, env.ctx);
    if (claim !== "ok") {
      if (claim === "limit") env.modelLimit = true;
      return null;
    }
    const res = await env.deps.llm(body);
    if (!res.ok) {
      await env.deps.recordUsage?.({
        empresaId: env.ctx.empresa_id,
        deviceId: env.input.deviceId,
        model,
        inputTokens: 0,
        cachedInputTokens: 0,
        outputTokens: 0,
        latencyMs: 0,
        outcome: "error",
      });
      return null;
    }
    const msg: Record<string, unknown> = res.data?.choices?.[0]?.message ?? {};
    type ToolCall = { id: string; function: { name: string; arguments: string } };
    const toolCalls: ToolCall[] = Array.isArray(msg.tool_calls)
      ? (msg.tool_calls as ToolCall[])
      : [];
    const content = typeof msg.content === "string" ? msg.content.trim() : "";
    await env.deps.recordUsage?.({
      empresaId: env.ctx.empresa_id,
      deviceId: env.input.deviceId,
      model: res.model,
      ...extractUsage(res.data),
      latencyMs: res.latencyMs,
      outcome: content || toolCalls.length ? "ok" : "empty",
    });

    if (toolCalls.length) {
      messages.push({ role: "assistant", content: msg.content ?? null, tool_calls: toolCalls });
      for (const call of toolCalls) {
        let args: Record<string, unknown> = {};
        try {
          const parsed = JSON.parse(call.function.arguments || "{}");
          if (isObject(parsed)) args = parsed;
        } catch {
          // argumentos inválidos: a ferramenta devolve erro de validação
        }
        let result: unknown;
        try {
          result = await runTool(env, call.function.name, args);
        } catch {
          env.deps.log?.({ at: "pedidos_ai", error: "tool_exception", tool: call.function.name });
          result = { ok: false, erro: "Falha interna na ferramenta." };
        }
        messages.push({ role: "tool", tool_call_id: call.id, content: JSON.stringify(result) });
      }
      if (env.handoff) return null;
      continue;
    }
    if (!content) return null;

    // Guardrail de preço: só valor do cardápio ou do ai_quote.
    const bad = findUnverifiedPrices(content, allowedPrices(env.menu, env.state));
    if (bad.length) {
      if (priceRetried) return AI_PRICE_FALLBACK_REPLY;
      priceRetried = true;
      messages.push({ role: "assistant", content });
      messages.push({
        role: "system",
        content: `Sua resposta citou valor que não veio do cardápio nem de montar_carrinho (${bad.map(formatBRL).join(", ")}). Reescreva usando somente preços do cardápio ou o resumo da ferramenta.`,
      });
      continue;
    }
    return content;
  }
  return null;
}

function pushHistory(state: AiState, r: "u" | "a", t: string) {
  state.history.push({ r, t: t.slice(0, 600) });
  if (state.history.length > AI_HISTORY_LIMIT)
    state.history.splice(0, state.history.length - AI_HISTORY_LIMIT);
}

async function saveConversation(
  deps: AiDeps,
  input: AiTurnInput,
  mode: "ai" | "human",
  humanUntilMs: number | null,
  state: AiState,
) {
  try {
    const r = await deps.service.rpc("ai_conversation_save", {
      p_device_id: input.deviceId,
      p_phone_e164: input.phone,
      p_mode: mode,
      p_human_until: humanUntilMs ? new Date(humanUntilMs).toISOString() : null,
      p_cart: state,
      p_last_quote: state.draft
        ? { amounts: state.draft.amounts, menu_version_id: state.draft.menu_version_id }
        : null,
    });
    if (r.error) deps.log?.({ at: "pedidos_ai", error: "conversation_save" });
  } catch {
    deps.log?.({ at: "pedidos_ai", error: "conversation_save_exception" });
  }
}

async function safeReply(deps: AiDeps, text: string) {
  try {
    await deps.reply(text.slice(0, 1500));
  } catch {
    deps.log?.({ at: "pedidos_ai", error: "reply_failed" });
  }
}

/**
 * Teto mensal de chamadas ao modelo (LLM e transcrição) da loja: `ai_model_call_claim` soma 1 de
 * forma atômica só se ainda está abaixo do teto (o valor está no banco). Erro ou resposta inválida
 * não chama o modelo (falha fechada).
 */
async function claimModelCall(deps: AiDeps, ctx: AiContext): Promise<"ok" | "limit" | "error"> {
  try {
    const r = await deps.service.rpc("ai_model_call_claim", { p_restaurant_id: ctx.restaurant_id });
    const row = firstRow(r.data);
    if (r.error || !isObject(row) || typeof row.allowed !== "boolean") {
      deps.log?.({ at: "pedidos_ai", error: "model_call_claim" });
      return "error";
    }
    if (row.allowed) return "ok";
    deps.log?.({ at: "pedidos_ai", event: "model_call_limit", restaurant_id: ctx.restaurant_id });
    return "limit";
  } catch {
    deps.log?.({ at: "pedidos_ai", error: "model_call_claim_exception" });
    return "error";
  }
}

/**
 * Limite por contato/hora, contado no banco de forma atômica (`ai_contact_rate_hit`): mensagens
 * simultâneas não passam do teto. Erro ou resposta inválida bloqueia sem aviso (falha fechada).
 */
async function hitContactRate(
  deps: AiDeps,
  input: AiTurnInput,
): Promise<{ allowed: boolean; notify: boolean }> {
  try {
    const r = await deps.service.rpc("ai_contact_rate_hit", {
      p_device_id: input.deviceId,
      p_phone_e164: input.phone,
    });
    const row = firstRow(r.data);
    if (!r.error && isObject(row) && typeof row.allowed === "boolean") {
      return { allowed: row.allowed, notify: row.notify === true };
    }
    deps.log?.({ at: "pedidos_ai", error: "contact_rate_hit" });
  } catch {
    deps.log?.({ at: "pedidos_ai", error: "contact_rate_hit_exception" });
  }
  return { allowed: false, notify: false };
}

async function addUsage(deps: AiDeps, ctx: AiContext, conversations: number, audioSeconds: number) {
  if (conversations <= 0 && audioSeconds <= 0) return;
  try {
    await deps.service.rpc("ai_usage_add", {
      p_restaurant_id: ctx.restaurant_id,
      p_conversations: conversations,
      p_audio_seconds: audioSeconds,
    });
  } catch {
    deps.log?.({ at: "pedidos_ai", error: "usage_add" });
  }
}

/** Humano assume por 60 min: grava o modo e manda a mensagem de passagem. A IA fica calada. */
async function handoff(
  deps: AiDeps,
  ctx: AiContext,
  input: AiTurnInput,
  state: AiState,
  nowMs: number,
  userText?: string,
  messageOverride?: string,
) {
  if (userText) pushHistory(state, "u", userText);
  state.fails = 0;
  const message = messageOverride ?? str(ctx.settings.handoff_message) ?? AI_DEFAULT_HANDOFF;
  pushHistory(state, "a", message);
  await saveConversation(deps, input, "human", nowMs + AI_HUMAN_MINUTES * 60_000, state);
  await safeReply(deps, message);
}

/** Um turno completo: áudio, LLM com ferramentas, guardrails, resposta, estado e uso. */
export async function runAiTurn(deps: AiDeps, ctx: AiContext, input: AiTurnInput): Promise<void> {
  const nowMs = (deps.now ?? Date.now)();
  const state = parseState(ctx.conversation?.cart);
  const isNewConversation = state.history.length === 0 && !state.draft && !state.last_order;
  state.turn += 1;

  // Limites ANTES de qualquer chamada ao modelo (e da transcrição).
  // O teto vem do banco (ai_context_for_device.usage.fair_use_limit), nunca de número no código.
  const monthly = ctx.usage?.ai_orders_month ?? 0;
  const fairUse = ctx.usage?.fair_use_limit ?? null;
  if (fairUse !== null && monthly >= fairUse) {
    deps.log?.({ at: "pedidos_ai", event: "fair_use_limit", restaurant_id: ctx.restaurant_id });
    await handoff(deps, ctx, input, state, nowMs, undefined, AI_FAIR_USE_HANDOFF);
    return;
  }
  const rate = await hitContactRate(deps, input);
  if (!rate.allowed) {
    deps.log?.({ at: "pedidos_ai", event: "contact_rate_limit", restaurant_id: ctx.restaurant_id });
    // Avisa uma vez por janela (o banco diz quando); as demais ficam sem resposta e sem custo.
    if (rate.notify) await safeReply(deps, AI_RATE_LIMIT_REPLY);
    return;
  }
  let audioSeconds = 0;
  let text = input.text.trim();

  // Áudio: com módulo transcreve; sem módulo responde que só lê texto.
  if (input.audio || !text) {
    if (!input.audio || !ctx.audio_enabled || !deps.transcribe) {
      await safeReply(deps, AI_TEXT_ONLY_REPLY);
      return;
    }
    // A transcrição também conta no teto mensal de chamadas ao modelo.
    const claim = await claimModelCall(deps, ctx);
    if (claim === "limit") {
      await handoff(deps, ctx, input, state, nowMs, undefined, AI_FAIR_USE_HANDOFF);
      return;
    }
    if (claim === "error") {
      await safeReply(deps, AI_AUDIO_FAILED_REPLY);
      return;
    }
    const t = await deps
      .transcribe(input.audio, { empresaId: ctx.empresa_id, deviceId: input.deviceId })
      .catch(() => null);
    if (!t || !t.text.trim()) {
      state.fails += 1;
      if (state.fails >= 2) {
        await handoff(deps, ctx, input, state, nowMs);
        return;
      }
      await saveConversation(deps, input, "ai", null, state);
      await safeReply(deps, AI_AUDIO_FAILED_REPLY);
      return;
    }
    text = t.text.trim();
    audioSeconds = Math.max(0, Math.round(t.seconds));
  }

  const menu = await getMenu(deps, ctx.restaurant_id);
  if (!menu) {
    deps.log?.({ at: "pedidos_ai", error: "menu_unavailable" });
    await safeReply(deps, AI_LLM_FAILED_REPLY);
    await addUsage(deps, ctx, 0, audioSeconds);
    return;
  }

  const env: ToolEnv = { deps, ctx, input, state, menu, nowMs, handoff: false };
  const history = state.history.map((h) => ({
    role: h.r === "u" ? "user" : "assistant",
    content: h.t,
  }));
  history.push({ role: "user", content: text.slice(0, 1000) });
  const messages = cacheFriendlyMessages(
    buildStablePrompt(ctx.settings, menu),
    dynamicPrompt(menu, state, nowMs),
    history,
    null,
  ) as Message[];
  const cacheKey = await promptCacheKey(`pedidos-ai:${ctx.restaurant_id}:${menu.etag}`);

  const llmText = await runLlmLoop(env, messages, cacheKey);
  await addUsage(deps, ctx, isNewConversation ? 1 : 0, audioSeconds);

  if (env.modelLimit) {
    await handoff(deps, ctx, input, state, nowMs, text, AI_FAIR_USE_HANDOFF);
    return;
  }
  if (env.handoff) {
    await handoff(deps, ctx, input, state, nowMs, text);
    return;
  }

  let reply = llmText;
  let understood = true;
  if (reply === null) {
    reply = AI_LLM_FAILED_REPLY;
    understood = false;
  } else if (reply.includes(AI_NOT_UNDERSTOOD_MARKER)) {
    reply = reply.split(AI_NOT_UNDERSTOOD_MARKER).join("").trim() || AI_LLM_FAILED_REPLY;
    understood = false;
  }
  state.fails = understood ? 0 : state.fails + 1;
  // Depois de 2 falhas seguidas de entendimento, chama humano.
  if (state.fails >= 2) {
    await handoff(deps, ctx, input, state, nowMs, text);
    return;
  }
  pushHistory(state, "u", text);
  pushHistory(state, "a", reply);
  await saveConversation(deps, input, "ai", null, state);
  await safeReply(deps, reply);
}

// ---------------------------------------------------------------- gancho do inbound

export type AiHookInput = AiTurnInput;
export type AiHookOutcome = { taken: false } | { taken: true; action: "ai" | "ai_human" };

export interface AiInboundHook {
  enabled: boolean;
  handle: (input: AiHookInput) => Promise<AiHookOutcome>;
}

const queues = new Map<string, Promise<unknown>>();

/** Fila por contato: dois turnos do mesmo contato nunca correm juntos. */
function enqueue(key: string, task: () => Promise<void>): Promise<void> {
  const prev = queues.get(key) ?? Promise.resolve();
  const next = prev.then(task, task).catch(() => undefined);
  queues.set(key, next);
  void next.finally(() => {
    if (queues.get(key) === next) queues.delete(key);
  });
  return next;
}

export function createAiHook(deps: AiDeps, enabled: boolean): AiInboundHook {
  return {
    enabled,
    async handle(input) {
      if (!enabled) return { taken: false };
      const ctx = await loadAiContext(deps.service, input.deviceId, input.phone);
      const decision = decideAi(ctx, (deps.now ?? Date.now)());
      if (decision === "off" || !ctx) return { taken: false };
      if (decision === "human") return { taken: true, action: "ai_human" };
      const task = enqueue(`${input.deviceId}:${input.phone}`, async () => {
        try {
          await runAiTurn(deps, ctx, input);
        } catch {
          deps.log?.({ at: "pedidos_ai", error: "turn_exception" });
        }
      });
      if (deps.schedule) deps.schedule(task);
      else await task;
      return { taken: true, action: "ai" };
    },
  };
}
