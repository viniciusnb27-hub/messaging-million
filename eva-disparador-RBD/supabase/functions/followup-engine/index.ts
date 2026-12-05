import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import { blacklistPhoneMatches, readBlacklistRows } from "../_shared/blacklist.ts";
import { isConversationDisinterest } from "../_shared/optout.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { type FollowupVars, renderFollowupTemplate } from "../_shared/followup-engine.ts";
import { runWhatsAppChatFollowups } from "../_shared/whatsapp-chat-followup.ts";
import { proximaJanelaProativa } from "../_shared/mensagensVariadasSchedule.ts";
import { checkContactFrequency, recordProactiveContact } from "../_shared/contactFrequency.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

type Candidate = {
  touch_kind: string;
  step_no: number;
  subject_ref: string;
  tenant_id: string;
  conv_id: string;
  anchor_ts: string;
  body_template: string;
  vars: FollowupVars;
};

// Follow-up por template (lead sem resposta, proposta, cadastro, pagamento). Nasce
// desligado: precisa de EVA_FOLLOWUP_ENGINE_ENABLED=true no scheduler, de
// OUTBOUND_MESSAGES_ENABLED e de settings.enabled da empresa. Opt-out, blacklist,
// limite e saúde do chip são aplicados aqui e em deliverTextMessage.
serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;
  const json = (body: unknown, status = 200) =>
    new Response(JSON.stringify(body), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });

  try {
    await requireInternalRequest(req);
    const supabase = createServiceClient();
    if (
      Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true" &&
      req.headers.get("x-eva-outbound-enabled") !== "true"
    ) {
      return json({ ok: true, skipped: "outbound_disabled" });
    }
    const { data: lease } = await supabase.rpc("acquire_job_lease", {
      p_job_name: "followup-engine",
      p_lease_seconds: 290,
    });
    if (!lease) return json({ ok: true, skipped: "lease_held" });

    const { data: candidates, error } = await supabase.rpc("eva_followup_candidates", {
      p_limit: 50,
    });
    if (error) throw error;

    let sent = 0;
    let deferred = 0;
    for (const cand of (candidates ?? []) as Candidate[]) {
      // A fila de follow-ups é derivada por RPC (não tem next_attempt_at para remarcar).
      // Deixar o candidato para o próximo ciclo mantém o toque sem claim até a janela abrir.
      const agora = new Date();
      const proximaJanela = proximaJanelaProativa(agora);
      if (proximaJanela.getTime() > agora.getTime()) {
        logEvent("followup_engine_window_deferred", {
          conversation_id: cand.conv_id,
          touch_kind: cand.touch_kind,
          step_no: cand.step_no,
          deferred_until: proximaJanela.toISOString(),
        });
        deferred++;
        continue;
      }
      // Portão ANTES de reservar o toque: janela de 8h às 20h, teto diário por chip e
      // capacidade do grupo de chips. Se negar (ou falhar a leitura), o passo não é gasto e
      // volta como candidato no próximo ciclo.
      const { data: gate, error: gateError } = await supabase.rpc("eva_followup_send_gate", {
        p_conversation: cand.conv_id,
      });
      if (gateError || (gate as { allowed?: boolean } | null)?.allowed !== true) {
        logEvent("followup_engine_gate_deferred", {
          conversation_id: cand.conv_id,
          touch_kind: cand.touch_kind,
          reason: gateError ? "gate_unavailable" : ((gate as { reason?: string })?.reason ?? null),
        });
        deferred++;
        continue;
      }
      // Teto de contato proativo por pessoa somando canais (flag eva.teto_contato_canais).
      // Também ANTES de reservar o toque: no modo enforce, quem já recebeu contato hoje ou na
      // semana volta como candidato depois. No modo sombra só marca o que bloquearia.
      const { data: target } = await supabase
        .from("conversations")
        .select("contact_number")
        .eq("id", cand.conv_id)
        .maybeSingle();
      const rpc = (fn: string, args: Record<string, unknown>) => supabase.rpc(fn, args);
      const frequency = await checkContactFrequency(rpc, {
        empresaId: cand.tenant_id,
        channel: "whatsapp",
        destination: String(target?.contact_number ?? ""),
      });
      if (!frequency.allowed) {
        logEvent("followup_engine_contact_frequency_deferred", {
          message: "Follow-up adiado: a pessoa já atingiu o teto de contatos proativos.",
          code: "followup_contact_frequency_limited",
          conversation_id: cand.conv_id,
          touch_kind: cand.touch_kind,
          reason: frequency.reason,
        });
        deferred++;
        continue;
      }
      const touchId = await claim(supabase, cand);
      if (!touchId) continue;
      const finish = (status: "SENT" | "FAILED" | "SKIPPED", reason?: string) =>
        supabase.rpc("eva_followup_finish", {
          p_touch: touchId,
          p_status: status,
          p_reason: reason ?? null,
        });

      const { data: conv } = await supabase
        .from("conversations")
        .select(
          "id, agent_id, device_id, contact_number, status, agent_paused, agents(id, status, user_id)",
        )
        .eq("id", cand.conv_id)
        .maybeSingle();
      const agent = conv?.agents as unknown as {
        id: string;
        status: string;
        user_id: string;
      } | null;
      // A lista de candidatos é lida antes; um atendente que assumiu a conversa (pausa,
      // transferência ou encerramento) nesse meio tempo não pode receber um follow-up da IA.
      if (
        !conv ||
        !agent ||
        agent.status !== "active" ||
        !conv.device_id ||
        conv.status !== "active" ||
        conv.agent_paused === true
      ) {
        await finish("SKIPPED", "conversation_unavailable");
        continue;
      }

      const { data: publicDevice } = await supabase
        .from("devices")
        .select("id, provider, instance_name, status")
        .eq("id", conv.device_id)
        .maybeSingle();
      if (!publicDevice || publicDevice.status !== "connected") {
        await finish("SKIPPED", "device_unavailable");
        continue;
      }

      const canonical = canonicalPhone(conv.contact_number);
      const { data: blRows, error: blError } = await readBlacklistRows(
        supabase,
        { user_id: agent.user_id },
        "id, phone",
      );
      // Sem ler a blacklist não dá para saber quem pediu para sair: não envia (falha fechada).
      if (blError || !blRows) {
        logEvent("followup_engine_blacklist_unavailable", { conversation_id: conv.id });
        await finish("SKIPPED", "blacklist_unavailable");
        continue;
      }
      if (
        (blRows || []).some((row: { phone?: string | null }) =>
          blacklistPhoneMatches(row.phone, canonical),
        )
      ) {
        await finish("SKIPPED", "blacklisted");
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
        await finish("SKIPPED", "disinterest");
        continue;
      }

      // Última barreira antes do envio: descadastro (por lead e por telefone), preferência
      // "não quero" e cliente cancelado, lidos na hora e não na montagem da lista de candidatos.
      // Qualquer erro na leitura bloqueia o envio.
      const { data: blocked, error: blockedError } = await supabase.rpc(
        "eva_whatsapp_contact_blocked",
        { p_empresa_id: cand.tenant_id, p_phone: conv.contact_number },
      );
      if (blockedError || blocked !== false) {
        logEvent("followup_engine_contact_blocked", {
          conversation_id: conv.id,
          touch_kind: cand.touch_kind,
          check_failed: Boolean(blockedError),
        });
        await finish("SKIPPED", blockedError ? "suppression_unavailable" : "suppressed");
        continue;
      }

      try {
        await deliverTextMessage(
          {
            service: supabase,
            device: { ...publicDevice, ...(await getDeviceCredentials(supabase, publicDevice.id)) },
            conversationId: conv.id,
            agentId: agent.id,
            source: "followup",
            idempotencyKey: `followup-engine:${touchId}`,
          },
          conv.contact_number,
          renderFollowupTemplate(cand.body_template, cand.vars),
        );
      } catch (err) {
        logEvent("followup_engine_delivery_skipped", {
          conversation_id: conv.id,
          touch_kind: cand.touch_kind,
          error_type: err instanceof Error ? err.name : typeof err,
          status: (err as { status?: number } | null)?.status ?? null,
        });
        await finish("FAILED", "delivery_refused");
        continue;
      }
      await finish("SENT");
      sent++;
      if (
        !(await recordProactiveContact(rpc, {
          empresaId: cand.tenant_id,
          channel: "whatsapp",
          destination: conv.contact_number,
          source: "followup",
          wouldBlock: frequency.wouldBlock,
        }))
      ) {
        logEvent("followup_engine_contact_frequency_record_failed", {
          message: "Follow-up enviado, mas não consegui registrar o contato no teto por pessoa.",
          code: "followup_contact_frequency_record_failed",
          conversation_id: conv.id,
        });
      }
    }
    // MobiMedical pelo WhatsApp (flag eva.whatsapp_cadastro_chat): retomada do cadastro e
    // boas-vindas depois do pagamento, com as mesmas travas.
    const chat = await runWhatsAppChatFollowups(supabase);
    return json({ ok: true, processed: sent + chat.sent, deferred: deferred + chat.deferred });
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 500;
    logEvent("followup_engine_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
      status,
      code: error instanceof HttpError ? error.code : null,
    });
    return json({ error: "Não foi possível executar o motor de follow-up." }, status);
  }
});

async function claim(supabase: SupabaseClient, cand: Candidate): Promise<string | null> {
  const { data } = await supabase.rpc("eva_followup_claim", {
    p_kind: cand.touch_kind,
    p_step: cand.step_no,
    p_subject: cand.subject_ref,
    p_empresa: cand.tenant_id,
    p_conversation: cand.conv_id,
    p_anchor: cand.anchor_ts,
  });
  return (data as string | null) ?? null;
}
