import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  corsHeaders as buildCorsHeaders,
  handlePreflight,
  logEvent,
} from "../_shared/request-security.ts";

// Follow-up legado APOSENTADO (revisão 25/10/2026, item 13).
//
// Este job mandava texto fixo a toda conversa ativa, sem janela de horário comercial, sem flag
// por agente, sem olhar descadastro (crm_contact_suppressions), preferência nem status do
// cliente, e lia no máximo 1000 conversas por vez. O motor por template (followup-engine) faz
// tudo isso: horário comercial por empresa, supressão e preferência por lead e por telefone,
// status do cliente, limite de toques e saúde do chip.
//
// A função continua existindo só para o agendador e o systemd que ainda a chamam não falharem:
// responde 200 e não lê conversa, não abre lease e não envia nada. Não há flag que a reative.
// Para reativar follow-up, ligue o motor por template na empresa (eva_followup_settings).
//
// Não confere credencial de propósito: não lê nem escreve nada, então não há o que proteger, e uma
// credencial desalinhada (401/503) não pode derrubar o agendador por causa de um job aposentado.
serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    logEvent("followup_cron_retired", {});
    return new Response(JSON.stringify({ ok: true, skipped: "retired", processed: 0 }), {
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  } catch (error) {
    logEvent("followup_cron_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return new Response(
      JSON.stringify({ error: "Não foi possível executar o job de follow-up." }),
      {
        status: 500,
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  }
});
