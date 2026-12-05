// Gancho do inbound do uazapi-webhook para devices com conexão de loja do MobiPedidos (Trem 1).
// Atrás de EVA_PEDIDOS_WHATSAPP_ENABLED. Device sem conexão de loja (ou flag desligada, ou RPC
// indisponível) devolve `handled: false` sem nenhum efeito: o fluxo atual segue intocado.
import {
  isOptOutText,
  menuReplyText,
  toE164,
  WA_MENU_REPLY_WINDOW_SECONDS,
  WA_OPT_OUT_CONFIRMATION,
} from "./pedidos-whatsapp-shared.ts";
import type { AiInboundHook, AudioInput } from "./pedidos-ai-agent.ts";

export type RpcResult = { data: unknown; error: { message?: string; code?: string } | null };
export type RpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => PromiseLike<RpcResult>;
};

export type InboundOutcome =
  | { handled: false }
  | {
      handled: true;
      action: "opt_out" | "menu_reply" | "menu_throttled" | "ignored" | "error" | "ai" | "ai_human";
    };

export interface InboundDeps {
  enabled: boolean;
  service: RpcClient | null;
  /** Responde ao contato na instância da loja (já passa pelo guarda de efeito externo). */
  reply: (text: string) => Promise<void>;
  now?: () => number;
  /** Memória do 12 h neste isolate; só é usada se a RPC de claim ainda não existir. */
  memory?: Map<string, number>;
  log?: (event: Record<string, unknown>) => void;
  /** Agente de IA (Trem 2). Ausente ou desligado: o comportamento do Trem 1 fica igual. */
  ai?: AiInboundHook;
}

type StoreConnection = {
  restaurant_id?: string;
  status?: string | null;
  bot_enabled?: boolean | null;
  menu_reply_enabled?: boolean | null;
  store_menu_url?: string | null;
};

const defaultMemory = new Map<string, number>();

/**
 * Janela de 12 h por contato. Preferência: RPC `whatsapp_menu_reply_claim` (estado no banco, a F1
 * precisa criar). Enquanto ela não existir, cai numa memória do isolate: no pior caso o contato
 * recebe o link de novo depois de um cold start. Nunca bloqueia o opt-out.
 */
async function claimMenuWindow(
  deps: InboundDeps,
  service: RpcClient,
  deviceId: string,
  phone: string,
): Promise<boolean> {
  const now = (deps.now ?? Date.now)();
  try {
    const r = await service.rpc("whatsapp_menu_reply_claim", {
      p_device_id: deviceId,
      p_phone_e164: phone,
      p_window_seconds: WA_MENU_REPLY_WINDOW_SECONDS,
    });
    if (!r.error && typeof r.data === "boolean") return r.data;
  } catch {
    // cai na memória
  }
  const memory = deps.memory ?? defaultMemory;
  const key = `${deviceId}:${phone}`;
  const last = memory.get(key);
  if (last !== undefined && now - last < WA_MENU_REPLY_WINDOW_SECONDS * 1000) return false;
  memory.set(key, now);
  if (memory.size > 5000) {
    for (const [k, t] of memory) {
      if (now - t >= WA_MENU_REPLY_WINDOW_SECONDS * 1000) memory.delete(k);
    }
  }
  return true;
}

/**
 * SAIR: dedup por id da mensagem e no máximo 1 confirmação por contato a cada 24 h, no banco
 * (RPC service-only `whatsapp_optout_confirm_claim`). Sem a RPC ou com erro, não confirma: o
 * opt-out já foi gravado e a confirmação é só cortesia (falha fechada contra repetição).
 */
async function claimOptOutConfirmation(
  service: RpcClient,
  deviceId: string,
  phone: string,
  messageId: string | null | undefined,
): Promise<boolean> {
  try {
    const r = await service.rpc("whatsapp_optout_confirm_claim", {
      p_device_id: deviceId,
      p_phone_e164: phone,
      p_message_id: messageId ?? null,
    });
    return !r.error && r.data === true;
  } catch {
    return false;
  }
}

async function touchInbound(
  service: RpcClient,
  deviceId: string,
  phone: string,
  log: (e: Record<string, unknown>) => void,
): Promise<void> {
  try {
    const r = await service.rpc("whatsapp_inbound_touch", {
      p_device_id: deviceId,
      p_phone_e164: phone,
    });
    if (r.error) log({ at: "pedidos_inbound", error: "inbound_touch_rpc" });
  } catch {
    log({ at: "pedidos_inbound", error: "inbound_touch_exception" });
  }
}

export async function handlePedidosInbound(
  deps: InboundDeps,
  input: {
    deviceId: string;
    contactNumber: string;
    text: string;
    contactName?: string | null;
    messageId?: string | null;
    audio?: AudioInput | null;
  },
): Promise<InboundOutcome> {
  if (!deps.enabled || !deps.service) return { handled: false };
  const log = (e: Record<string, unknown>) => deps.log?.(e);

  let connection: StoreConnection | null = null;
  try {
    const r = await deps.service.rpc("whatsapp_connection_for_device", {
      p_device_id: input.deviceId,
    });
    if (r.error) return { handled: false };
    const row = Array.isArray(r.data) ? r.data[0] : r.data;
    if (row && typeof row === "object" && (row as StoreConnection).restaurant_id) {
      connection = row as StoreConnection;
    }
  } catch {
    return { handled: false };
  }
  if (!connection) return { handled: false };

  // A partir daqui o device é de loja: o fluxo EVA não roda, mesmo se algo falhar.
  const phone = toE164(input.contactNumber);
  if (!phone) return { handled: true, action: "ignored" };

  // O contato escreveu para a loja (webhook autenticado do device): o banco registra o hash por
  // 24 h. Sem esse registro, a faixa pedido_mobipedidos limita o destino a 5 avisos por dia
  // (proteção contra pedido feito com o telefone de outra pessoa). Falha não bloqueia a resposta;
  // no pior caso o contato cai no limite menor.
  await touchInbound(deps.service, input.deviceId, phone, log);

  try {
    if (isOptOutText(input.text)) {
      const r = await deps.service.rpc("whatsapp_opt_out", {
        p_device_id: input.deviceId,
        p_phone_e164: phone,
      });
      if (r.error) {
        log({ at: "pedidos_inbound", error: "opt_out_rpc" });
        return { handled: true, action: "error" };
      }
      // O opt-out acima é idempotente e sempre gravado; só a confirmação é limitada.
      if (await claimOptOutConfirmation(deps.service, input.deviceId, phone, input.messageId)) {
        await deps.reply(WA_OPT_OUT_CONFIRMATION);
      }
      return { handled: true, action: "opt_out" };
    }

    // Trem 2: a IA assume depois do opt-out. Falha ou "não" do banco cai no Trem 1.
    if (deps.ai?.enabled && connection.bot_enabled !== false && connection.status === "connected") {
      try {
        const ai = await deps.ai.handle({
          deviceId: input.deviceId,
          phone,
          text: input.text,
          contactName: input.contactName,
          messageId: input.messageId,
          audio: input.audio,
        });
        if (ai.taken) return { handled: true, action: ai.action };
      } catch {
        log({ at: "pedidos_inbound", error: "ai_hook" });
      }
    }

    if (
      connection.menu_reply_enabled === false ||
      connection.bot_enabled === false ||
      connection.status !== "connected" ||
      !connection.store_menu_url
    ) {
      return { handled: true, action: "ignored" };
    }
    if (!(await claimMenuWindow(deps, deps.service, input.deviceId, phone))) {
      return { handled: true, action: "menu_throttled" };
    }
    await deps.reply(menuReplyText(connection.store_menu_url));
    return { handled: true, action: "menu_reply" };
  } catch {
    log({ at: "pedidos_inbound", error: "unexpected" });
    return { handled: true, action: "error" };
  }
}
