import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import { blacklistPhoneMatches, readBlacklistRows } from "../_shared/blacklist.ts";
import { isConversationDisinterest } from "../_shared/optout.ts";
import { canonicalPhone } from "../_shared/phone.ts";
import { type FollowupVars, renderFollowupTemplate } from "../_shared/followup-engine.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  getDeviceCredentials,
  handlePreflight,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

type Candidate = {
  touch_kind: "satisfaction_survey" | "referral_request";
  subject_ref: string;
  tenant_id: string;
  lead_id: string;
  conv_id: string;
  anchor_ts: string;
  body_template: string;
  vars: FollowupVars;
};

// Pós-consulta (noite N3): pesquisa de satisfação e pedido de indicação. Nasce desligado:
// precisa de EVA_POSTCONSULT_ENGINE_ENABLED=true no agendador, de OUTBOUND_MESSAGES_ENABLED e da
// flag da empresa (eva.satisfaction_survey / eva.referral_request). A janela de 8h às 20h é
// aplicada no banco (eva_postconsult_candidates); opt-out, blacklist, supressão, limite e saúde
// do chip são aplicados aqui e em deliverTextMessage; cada toque é reservado antes do envio
// (at-most-once) e a chave de idempotência do envio é o id do toque.
const MAX_PER_RUN = 20;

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
      p_job_name: "eva-postconsult-engine",
      p_lease_seconds: 290,
    });
    if (!lease) return json({ ok: true, skipped: "lease_held" });

    // Indicações que chegaram antes do lead existir (não envia nada).
    await supabase.rpc("eva_referral_resolve_pending", { p_limit: 100 });

    const { data: candidates, error } = await supabase.rpc("eva_postconsult_candidates", {
      p_limit: MAX_PER_RUN,
    });
    if (error) throw error;

    let sent = 0;
    for (const cand of ((candidates ?? []) as Candidate[]).slice(0, MAX_PER_RUN)) {
      const { data: touchId } = await supabase.rpc("eva_postconsult_claim", {
        p_kind: cand.touch_kind,
        p_subject: cand.subject_ref,
        p_empresa: cand.tenant_id,
        p_lead: cand.lead_id,
        p_conversation: cand.conv_id,
      });
      if (!touchId) continue;
      const finish = (status: "SENT" | "FAILED" | "SKIPPED", reason?: string) =>
        supabase.rpc("eva_postconsult_finish", {
          p_touch: touchId,
          p_status: status,
          p_reason: reason ?? null,
        });

      const vars: FollowupVars = { ...cand.vars };
      if (cand.touch_kind === "referral_request") {
        const link = await referralLink(supabase, cand.lead_id);
        if (!link) {
          await finish("SKIPPED", "referral_link_unavailable");
          continue;
        }
        vars.link = link;
      }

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

      // Última barreira: descadastro (por lead e por telefone), preferência "não quero" e
      // cliente cancelado. Qualquer erro na leitura bloqueia o envio.
      const { data: blocked, error: blockedError } = await supabase.rpc(
        "eva_whatsapp_contact_blocked",
        { p_empresa_id: cand.tenant_id, p_phone: conv.contact_number },
      );
      if (blockedError || blocked !== false) {
        logEvent("postconsult_contact_blocked", {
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
            idempotencyKey: `postconsult:${touchId}`,
          },
          conv.contact_number,
          renderFollowupTemplate(cand.body_template, vars),
        );
      } catch (err) {
        logEvent("postconsult_delivery_skipped", {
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
    }
    return json({ ok: true, processed: sent });
  } catch (error) {
    logEvent("postconsult_engine_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return json({ error: "Não foi possível executar o pós-consulta." }, 500);
  }
});

async function referralLink(supabase: SupabaseClient, leadId: string): Promise<string | null> {
  const { data, error } = await supabase.rpc("eva_referral_link_get", { p_lead_id: leadId });
  const result = data as { ok?: boolean; link?: string } | null;
  if (error || !result?.ok || typeof result.link !== "string") return null;
  return result.link;
}
