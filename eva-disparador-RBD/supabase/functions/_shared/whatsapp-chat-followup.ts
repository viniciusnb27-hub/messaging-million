// MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat, desligada): o followup-engine
// retoma o passo do cadastro de quem sumiu e dá as boas-vindas a quem pagou. Mesmas travas
// dos outros toques, lidas na hora: janela 8h-20h e teto do chip (eva_followup_send_gate),
// conversa ativa sem atendente, chip conectado, blacklist, desinteresse, opt-out, bloqueio e
// cliente CANCELADO (eva_whatsapp_contact_blocked). No máximo uma vez por toque.
import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage } from "./messageDelivery.ts";
import { blacklistPhoneMatches, readBlacklistRows } from "./blacklist.ts";
import { isConversationDisinterest } from "./optout.ts";
import { canonicalPhone } from "./phone.ts";
import { configuredPatientOrigin } from "./patient-origin.ts";
import { getDeviceCredentials, logEvent } from "./request-security.ts";
import { followupText } from "./whatsapp-chat-registration.ts";

type ChatCandidate = {
  session_id: string;
  conversation_id: string;
  empresa_id: string;
  // WELCOME_PAID: pagante sem sessão do chat (flag eva.welcome_pagante_sem_chat); session_id é o entitlement.
  kind: "RESUME" | "WELCOME" | "WELCOME_PAID";
  step: string;
};

type ServiceClient = SupabaseClient;

export async function runWhatsAppChatFollowups(
  supabase: ServiceClient,
): Promise<{ sent: number; deferred: number }> {
  const { data, error } = await supabase.rpc("eva_whatsapp_chat_followup_candidates", {
    p_limit: 50,
  });
  if (error) {
    // Without the migration the RPC does not exist yet: nothing to do.
    if (error.code !== "PGRST202") logEvent("followup_engine_chat_candidates_failed", {});
    return { sent: 0, deferred: 0 };
  }
  // Pagantes sem conversa ativa não recebem nada: só conta (flag OFF devolve 0).
  const { data: noConversation } = await supabase.rpc("eva_welcome_pagante_sem_conversa_count");
  if (typeof noConversation === "number" && noConversation > 0)
    logEvent("followup_engine_welcome_pagante_sem_conversa", { count: noConversation });
  const origin = configuredPatientOrigin();
  const links = { terms: `${origin}/termos`, privacy: `${origin}/privacidade`, portal: origin };
  let sent = 0;
  let deferred = 0;
  for (const cand of (data ?? []) as ChatCandidate[]) {
    const touchKind = `whatsapp_chat_${cand.kind.toLowerCase()}`;
    const text = followupText(cand.kind, cand.step, links);
    if (!text) continue;
    const skip = (reason: string) =>
      logEvent("followup_engine_chat_skipped", {
        conversation_id: cand.conversation_id,
        touch_kind: touchKind,
        reason,
      });

    const { data: gate, error: gateError } = await supabase.rpc("eva_followup_send_gate", {
      p_conversation: cand.conversation_id,
    });
    if (gateError || (gate as { allowed?: boolean } | null)?.allowed !== true) {
      deferred++;
      continue;
    }

    const { data: conv } = await supabase
      .from("conversations")
      .select("id, device_id, contact_number, status, agent_paused, agents(id, status, user_id)")
      .eq("id", cand.conversation_id)
      .maybeSingle();
    const agent = conv?.agents as unknown as { id: string; status: string; user_id: string } | null;
    if (
      !conv ||
      !agent ||
      agent.status !== "active" ||
      !conv.device_id ||
      conv.status !== "active" ||
      conv.agent_paused === true
    ) {
      skip("conversation_unavailable");
      continue;
    }
    const { data: publicDevice } = await supabase
      .from("devices")
      .select("id, provider, instance_name, status")
      .eq("id", conv.device_id)
      .maybeSingle();
    if (!publicDevice || publicDevice.status !== "connected") {
      skip("device_unavailable");
      continue;
    }
    const { data: blRows, error: blError } = await readBlacklistRows(
      supabase,
      { user_id: agent.user_id },
      "id, phone",
    );
    const canonical = canonicalPhone(conv.contact_number);
    if (
      blError ||
      !blRows ||
      blRows.some((row: { phone?: string | null }) => blacklistPhoneMatches(row.phone, canonical))
    ) {
      skip(blError || !blRows ? "blacklist_unavailable" : "blacklisted");
      continue;
    }
    const { data: lastUser } = await supabase
      .from("messages")
      .select("content")
      .eq("conversation_id", conv.id)
      .eq("role", "user")
      .order("created_at", { ascending: false })
      .limit(1);
    if (isConversationDisinterest(String(lastUser?.[0]?.content ?? ""))) {
      skip("disinterest");
      continue;
    }
    const { data: blocked, error: blockedError } = await supabase.rpc(
      "eva_whatsapp_contact_blocked",
      { p_empresa_id: cand.empresa_id, p_phone: conv.contact_number },
    );
    if (blockedError || blocked !== false) {
      skip(blockedError ? "suppression_unavailable" : "suppressed");
      continue;
    }

    const { data: marked } = await supabase.rpc("eva_whatsapp_chat_followup_mark", {
      p_session_id: cand.session_id,
      p_kind: cand.kind,
    });
    if (marked !== true) continue;
    try {
      await deliverTextMessage(
        {
          service: supabase,
          device: { ...publicDevice, ...(await getDeviceCredentials(supabase, publicDevice.id)) },
          conversationId: conv.id,
          agentId: agent.id,
          source: "followup",
          idempotencyKey: `whatsapp-chat-followup:${cand.session_id}:${cand.kind}:${cand.step}`,
        },
        conv.contact_number,
        text,
      );
      sent++;
    } catch (err) {
      logEvent("followup_engine_delivery_skipped", {
        conversation_id: conv.id,
        touch_kind: touchKind,
        error_type: err instanceof Error ? err.name : typeof err,
        status: (err as { status?: number } | null)?.status ?? null,
      });
    }
  }
  return { sent, deferred };
}
