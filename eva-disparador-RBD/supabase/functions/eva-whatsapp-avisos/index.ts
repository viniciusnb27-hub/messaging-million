import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { type SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import { deliverTextMessage, type TransactionalReason } from "../_shared/messageDelivery.ts";
import { ProviderError } from "../_shared/whatsappProvider.ts";
import { configuredPatientOrigin } from "../_shared/patient-origin.ts";
import {
  corsHeaders as buildCorsHeaders,
  createServiceClient,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

// Avisos internos pelo WhatsApp (Trem 47, F7): avisos ao vendedor/supervisor da franquia (F8) e
// alertas do sistema ao C-level (F14), um a um, pela faixa transacional 1:1. Nasce desligado:
// precisa de EVA_WHATSAPP_AVISOS_WORKER_ENABLED=true e OUTBOUND_MESSAGES_ENABLED no agendador e,
// por empresa, das flags eva.whatsapp_transacional e eva.whatsapp_avisos_internos. O banco decide
// (destinatário interno cadastrado, WhatsApp validado, opt-out, horário, limites) e registra.
// Contrato das filas: frentes-28-10/f47-7-motivos.md. Fila ausente (RPC ainda não criada) é pulada.

type Aviso = {
  id: string;
  empresa_id: string;
  destino: string;
  texto: string;
  device_id: string | null;
};

const MAX_PER_RUN = 20;
const SOURCES: Array<{
  name: "franquia" | "sistema";
  pick: string;
  mark: string;
  reason: TransactionalReason;
}> = [
  {
    name: "franquia",
    pick: "eva_franquia_avisos_whatsapp_pegar",
    mark: "eva_franquia_avisos_whatsapp_marcar",
    reason: "aviso_vendedor",
  },
  {
    name: "sistema",
    pick: "eva_sistema_alertas_whatsapp_pegar",
    mark: "eva_sistema_alertas_whatsapp_marcar",
    reason: "sistema",
  },
];

/** Chip conectado da empresa: o indicado no aviso, senão o primeiro conectado. */
async function deviceFor(supabase: SupabaseClient, aviso: Aviso) {
  let query = supabase
    .from("device_empresa_assignments")
    .select("device_id, devices(id, provider, instance_name, status)")
    .eq("empresa_id", aviso.empresa_id)
    .is("released_at", null);
  if (aviso.device_id) query = query.eq("device_id", aviso.device_id);
  const { data } = await query.limit(20);
  type Device = { id: string; provider: string; instance_name: string; status: string };
  for (const row of (data ?? []) as unknown as Array<{ devices: Device | Device[] | null }>) {
    const device = Array.isArray(row.devices) ? (row.devices[0] ?? null) : row.devices;
    if (device?.status === "connected") return device;
  }
  return null;
}

export function avisoStatusFor(error: unknown): { status: "recusado" | "falhou"; code: string } {
  if (error instanceof ProviderError) {
    return {
      status: error.status === 423 ? "recusado" : "falhou",
      code: error.code || "provider_error",
    };
  }
  return { status: "falhou", code: "unexpected" };
}

/**
 * Recusa passageira da faixa (flag ainda desligada, fora do horário, limite do dia, chip sem
 * folga ou indisponível): o item volta para a fila em vez de se perder. Opt-out, número não
 * validado e motivo inválido continuam definitivos.
 */
const TRANSIENT_CODES = new Set([
  "whatsapp_destination_not_allowed",
  "whatsapp_transactional_transactional_disabled",
  "whatsapp_transactional_internal_disabled",
  "whatsapp_transactional_external_effect_disabled",
  "whatsapp_transactional_outside_window",
  "whatsapp_transactional_contact_daily_limit",
  "whatsapp_transactional_chip_daily_limit",
  "whatsapp_transactional_chip_pool_capacity",
  "whatsapp_transactional_guard_unavailable",
  "external_effect_disabled",
  "external_effect_guard_unavailable",
  "device_unavailable",
]);
export function isTransientRefusal(code: string): boolean {
  return TRANSIENT_CODES.has(code) || code.startsWith("salvy_");
}

/**
 * Nº da tentativa para a chave de idempotência dos itens que voltam à fila depois de uma recusa
 * passageira (o outbox da 1ª tentativa fica fechado; a mesma chave daria
 * idempotent_delivery_closed). A fila só reentrega depois de `minutes`, então cada nova tentativa
 * cai numa faixa nova; dentro da mesma faixa a chave repete e não duplica.
 */
export function retryBucket(minutes: number, now = Date.now()): number {
  return Math.floor(now / (minutes * 60_000));
}

/** 8h às 20h em São Paulo: fora disso nada é pego das filas (espera a janela). */
export function insideSendingWindow(now = new Date()): boolean {
  const hour = Number(
    new Intl.DateTimeFormat("en-US", {
      timeZone: "America/Sao_Paulo",
      hour: "numeric",
      hourCycle: "h23",
    }).format(now),
  );
  return hour >= 8 && hour < 20;
}

type ReturnReminder = {
  reminderId: string;
  empresaId: string;
  clientId: string;
  scheduledAt: string;
  specialtyName: string | null;
};

/** Texto do lembrete de retorno (F11): data e hora de Brasília, sem dado clínico além da especialidade. */
export function returnReminderText(
  reminder: Pick<ReturnReminder, "scheduledAt" | "specialtyName">,
) {
  const when = new Date(reminder.scheduledAt);
  const day = when.toLocaleDateString("pt-BR", { timeZone: "America/Sao_Paulo" });
  const hour = when.toLocaleTimeString("pt-BR", {
    timeZone: "America/Sao_Paulo",
    hour: "2-digit",
    minute: "2-digit",
  });
  const specialty = reminder.specialtyName?.trim() ? ` de ${reminder.specialtyName.trim()}` : "";
  return `Olá! Passando para lembrar do seu retorno${specialty} em ${day} às ${hour} (horário de Brasília). Se precisar remarcar, é só responder aqui. Se não quiser mais mensagens, responda SAIR.`;
}

/**
 * Lembretes de retorno da clínica (F11): o banco entrega cada um uma vez
 * (eva_clinic_return_reminder_claim_due, já atrás da flag eva.clinic_retorno_lembrete) e o envio
 * passa pela faixa com o motivo lembrete_consulta. Destino = telefone do lead; chip = o da
 * conversa mais recente com ele na empresa.
 */
async function sendReturnReminders(supabase: SupabaseClient) {
  const counts = { sent: 0, refused: 0, failed: 0, retried: 0 };
  // Fora da janela não pega: o claim da F11 marca o lembrete como entregue.
  if (!insideSendingWindow()) return counts;
  // Recusa passageira devolve o lembrete à fila da F11 (eva_clinic_return_reminder_release).
  const release = async (reminderId: string, code: string) => {
    counts.retried++;
    const { error: releaseError } = await supabase.rpc("eva_clinic_return_reminder_release", {
      p_reminder_id: reminderId,
      p_retry_minutes: 30,
    });
    logEvent("whatsapp_retorno_retry", {
      reminder_id: reminderId,
      code,
      released: !releaseError,
    });
  };
  const { data, error } = await supabase.rpc("eva_clinic_return_reminder_claim_due", {
    p_limit: MAX_PER_RUN,
  });
  if (error) {
    logEvent("whatsapp_avisos_source_unavailable", {
      source: "retorno",
      error_code: error.code ?? "unknown",
    });
    return counts;
  }
  for (const reminder of ((Array.isArray(data) ? data : []) as ReturnReminder[]).slice(
    0,
    MAX_PER_RUN,
  )) {
    try {
      const { data: lead } = await supabase
        .from("crm_leads")
        .select("contact_number")
        .eq("id", reminder.clientId)
        .eq("empresa_id", reminder.empresaId)
        .maybeSingle();
      const destino = String(lead?.contact_number ?? "");
      const { data: conversation } = destino
        ? await supabase
            .from("conversations")
            .select("id, device_id")
            .eq("empresa_id", reminder.empresaId)
            .eq("contact_number", destino)
            .order("last_message_at", { ascending: false })
            .limit(1)
            .maybeSingle()
        : { data: null };
      const device = destino
        ? await deviceFor(supabase, {
            id: reminder.reminderId,
            empresa_id: reminder.empresaId,
            destino,
            texto: "",
            device_id: conversation?.device_id ?? null,
          })
        : null;
      if (!device) {
        if (destino) {
          await release(reminder.reminderId, "device_unavailable");
        } else {
          counts.refused++;
          logEvent("whatsapp_retorno_skipped", {
            reminder_id: reminder.reminderId,
            reason: "destination_missing",
          });
        }
        continue;
      }
      await deliverTextMessage(
        {
          service: supabase,
          device: { ...device, ...(await getDeviceCredentials(supabase, device.id)) },
          conversationId: conversation?.device_id === device.id ? conversation.id : null,
          source: "appointment_reminder",
          idempotencyKey: `retorno:${reminder.reminderId}:${retryBucket(30)}`,
          transactional: { reason: "lembrete_consulta", origin: "sistema" },
        },
        destino,
        returnReminderText(reminder),
      );
      counts.sent++;
    } catch (err) {
      const { status, code } = avisoStatusFor(err);
      if (isTransientRefusal(code)) {
        await release(reminder.reminderId, code);
        continue;
      }
      if (status === "recusado") counts.refused++;
      else counts.failed++;
      logEvent("whatsapp_retorno_not_sent", { reminder_id: reminder.reminderId, code });
    }
  }
  return counts;
}

type LinkRequest = {
  eventId: string;
  empresaId: string;
  leadId: string;
  kind: "pagamento" | "portal";
  attempt?: number;
  destino: string | null;
  nome: string | null;
  paymentUrl: string | null;
};

/** Texto do link pedido pelo funil (F4). Só https; sem link = não envia. */
export function linkRequestText(request: LinkRequest, portalUrl: string | null): string | null {
  const url = request.kind === "pagamento" ? request.paymentUrl : portalUrl;
  if (!url || !/^https:\/\//i.test(url)) return null;
  const nome = request.nome ? ` ${request.nome}` : "";
  return request.kind === "pagamento"
    ? `Olá${nome}! Aqui está o seu link de pagamento: ${url} . Qualquer dúvida, é só responder. Se não quiser mais mensagens, responda SAIR.`
    : `Olá${nome}! Aqui está o link do seu portal: ${url} . Qualquer dúvida, é só responder. Se não quiser mais mensagens, responda SAIR.`;
}

/**
 * Links pedidos no funil (eva_funnel_send_link da F4 grava crm.lead.link_requested): o banco
 * entrega cada pedido uma vez (eva_whatsapp_link_requests_claim) e o envio passa pela faixa:
 * pagamento = aviso_pagamento, portal = flow_crm. Portal usa EVA_PATIENT_PORTAL_URL (https).
 */
async function sendLinkRequests(supabase: SupabaseClient) {
  const counts = { sent: 0, refused: 0, failed: 0, retried: 0 };
  const { data, error } = await supabase.rpc("eva_whatsapp_link_requests_claim", {
    p_limit: MAX_PER_RUN,
  });
  if (error) {
    logEvent("whatsapp_avisos_source_unavailable", {
      source: "link",
      error_code: error.code ?? "unknown",
    });
    return counts;
  }
  const portalUrl = Deno.env.get("EVA_PATIENT_PORTAL_URL")?.trim() || null;
  for (const request of ((Array.isArray(data) ? data : []) as LinkRequest[]).slice(
    0,
    MAX_PER_RUN,
  )) {
    let status: "enviado" | "recusado" | "falhou" = "enviado";
    let code = "ok";
    try {
      const text = linkRequestText(request, portalUrl);
      const destino = String(request.destino ?? "");
      const { data: conversation } = destino
        ? await supabase
            .from("conversations")
            .select("id, device_id")
            .eq("empresa_id", request.empresaId)
            .eq("contact_number", destino)
            .order("last_message_at", { ascending: false })
            .limit(1)
            .maybeSingle()
        : { data: null };
      const device =
        text && destino
          ? await deviceFor(supabase, {
              id: request.eventId,
              empresa_id: request.empresaId,
              destino,
              texto: text,
              device_id: conversation?.device_id ?? null,
            })
          : null;
      if (!text) {
        status = "recusado";
        code = request.kind === "pagamento" ? "payment_link_missing" : "portal_url_unconfigured";
      } else if (!destino || !device) {
        status = "recusado";
        code = destino ? "device_unavailable" : "destination_missing";
      } else {
        await deliverTextMessage(
          {
            service: supabase,
            device: { ...device, ...(await getDeviceCredentials(supabase, device.id)) },
            conversationId: conversation?.device_id === device.id ? conversation.id : null,
            source: "followup",
            idempotencyKey: `link:${request.eventId}:${request.attempt ?? 1}`,
            transactional: {
              reason: request.kind === "pagamento" ? "aviso_pagamento" : "flow_crm",
              origin: "sistema",
            },
          },
          destino,
          text,
        );
      }
    } catch (err) {
      ({ status, code } = avisoStatusFor(err));
    }
    // Recusa passageira: o pedido volta para a fila em 30 min (eva_whatsapp_link_request_mark).
    const finalStatus = status !== "enviado" && isTransientRefusal(code) ? "adiado" : status;
    if (finalStatus === "enviado") counts.sent++;
    else if (finalStatus === "adiado") counts.retried++;
    else if (finalStatus === "recusado") counts.refused++;
    else counts.failed++;
    await supabase.rpc("eva_whatsapp_link_request_mark", {
      p_event_id: request.eventId,
      p_status: finalStatus,
      p_code: code,
    });
  }
  return counts;
}

type ProposalDelivery = {
  linkId: string;
  empresaId: string;
  leadId: string;
  attempt?: number;
  destino: string | null;
  conversationId: string | null;
  path: string | null;
  messageTemplate: string;
  /** `auditoria_venda` quando o banco entrega a confirmação da venda (flag eva.vender_auditoria_sem_link). */
  reason?: string;
};

/**
 * Texto da proposta profissional (F50-P): o banco monta o resumo e deixa {{link}}; aqui só entra
 * o link https do portal. Caminho fora do formato = não envia.
 */
export function proposalDeliveryText(delivery: ProposalDelivery, origin: string): string | null {
  const raw = String(delivery.messageTemplate ?? "");
  // Auditoria de venda sem link (o cliente responde SIM): só quando o banco marca reason = auditoria_venda.
  // Qualquer outra entrega continua exigindo o {{link}} e o caminho da proposta.
  if (delivery.reason === "auditoria_venda" && !raw.includes("{{link}}")) {
    return raw.trim() ? raw : null;
  }
  if (!/^\/proposta\/[A-Za-z0-9_-]{43}$/.test(delivery.path ?? "")) return null;
  if (!/^https:\/\//i.test(origin)) return null;
  const template = String(delivery.messageTemplate ?? "");
  if (!template.includes("{{link}}")) return null;
  return template.split("{{link}}").join(`${origin}${delivery.path}`);
}

/**
 * Propostas enviadas pela vendedora (eva_sales_proposal_send, flag eva.proposta_profissional): o
 * banco entrega cada link uma vez (eva_sales_proposal_deliveries_claim) e o envio passa pela faixa
 * transacional com o motivo flow_crm (venda antes do 1º pagamento é do Flow do CRM). SAIR,
 * blacklist, número que já escreveu, horário e limites são da própria faixa.
 */
async function sendProposalLinks(supabase: SupabaseClient) {
  const counts = { sent: 0, refused: 0, failed: 0, retried: 0 };
  const { data, error } = await supabase.rpc("eva_sales_proposal_deliveries_claim", {
    p_limit: MAX_PER_RUN,
  });
  if (error) {
    logEvent("whatsapp_avisos_source_unavailable", {
      source: "proposta",
      error_code: error.code ?? "unknown",
    });
    return counts;
  }
  const origin = configuredPatientOrigin();
  for (const delivery of ((Array.isArray(data) ? data : []) as ProposalDelivery[]).slice(
    0,
    MAX_PER_RUN,
  )) {
    let status: "enviado" | "recusado" | "falhou" = "enviado";
    let code = "ok";
    try {
      const text = proposalDeliveryText(delivery, origin);
      const destino = String(delivery.destino ?? "");
      const { data: conversation } = delivery.conversationId
        ? await supabase
            .from("conversations")
            .select("id, device_id")
            .eq("id", delivery.conversationId)
            .eq("empresa_id", delivery.empresaId)
            .maybeSingle()
        : { data: null };
      const device =
        text && destino
          ? await deviceFor(supabase, {
              id: delivery.linkId,
              empresa_id: delivery.empresaId,
              destino,
              texto: text,
              device_id: conversation?.device_id ?? null,
            })
          : null;
      if (!text) {
        status = "recusado";
        code = "proposal_text_invalid";
      } else if (!destino || !device) {
        status = "recusado";
        code = destino ? "device_unavailable" : "destination_missing";
      } else {
        await deliverTextMessage(
          {
            service: supabase,
            device: { ...device, ...(await getDeviceCredentials(supabase, device.id)) },
            conversationId: conversation?.device_id === device.id ? conversation.id : null,
            source: "followup",
            idempotencyKey: `proposta:${delivery.linkId}:${delivery.attempt ?? 1}`,
            transactional: { reason: "flow_crm", origin: "sistema" },
          },
          destino,
          text,
        );
      }
    } catch (err) {
      ({ status, code } = avisoStatusFor(err));
    }
    const finalStatus =
      status !== "enviado" && isTransientRefusal(code)
        ? "DEFERRED"
        : status === "enviado"
          ? "SENT"
          : status === "recusado"
            ? "REFUSED"
            : "FAILED";
    if (finalStatus === "SENT") counts.sent++;
    else if (finalStatus === "DEFERRED") counts.retried++;
    else if (finalStatus === "REFUSED") counts.refused++;
    else counts.failed++;
    await supabase.rpc("eva_sales_proposal_delivery_mark", {
      p_link_id: delivery.linkId,
      p_status: finalStatus,
      p_code: code,
    });
  }
  return counts;
}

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
    if (Deno.env.get("EVA_WHATSAPP_AVISOS_WORKER_ENABLED") !== "true") {
      return json({ ok: true, skipped: "worker_disabled" });
    }
    if (
      Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true" &&
      req.headers.get("x-eva-outbound-enabled") !== "true"
    ) {
      return json({ ok: true, skipped: "outbound_disabled" });
    }
    const supabase = createServiceClient();
    const { data: lease } = await supabase.rpc("acquire_job_lease", {
      p_job_name: "eva-whatsapp-avisos",
      p_lease_seconds: 110,
    });
    if (!lease) return json({ ok: true, skipped: "lease_held" });

    const result: Record<
      string,
      { sent: number; refused: number; failed: number; retried?: number }
    > = {};
    for (const source of SOURCES) {
      const counts = { sent: 0, refused: 0, failed: 0, retried: 0 };
      result[source.name] = counts;
      const { data: rows, error } = await supabase.rpc(source.pick, { p_limit: MAX_PER_RUN });
      if (error) {
        // Fila ainda não criada pela frente dona (PGRST202) ou indisponível: pula esta fonte.
        logEvent("whatsapp_avisos_source_unavailable", {
          source: source.name,
          error_code: error.code ?? "unknown",
        });
        continue;
      }
      for (const aviso of ((rows ?? []) as Aviso[]).slice(0, MAX_PER_RUN)) {
        let status: "enviado" | "recusado" | "falhou" = "enviado";
        let code = "ok";
        try {
          const device = await deviceFor(supabase, aviso);
          if (!device) {
            status = "recusado";
            code = "device_unavailable";
          } else {
            await deliverTextMessage(
              {
                service: supabase,
                device: { ...device, ...(await getDeviceCredentials(supabase, device.id)) },
                conversationId: null,
                source: "followup",
                idempotencyKey: `aviso:${source.name}:${aviso.id}:${retryBucket(15)}`,
                persistMessage: false,
                transactional: { reason: source.reason, origin: "sistema" },
              },
              aviso.destino,
              aviso.texto,
            );
          }
        } catch (err) {
          ({ status, code } = avisoStatusFor(err));
        }
        // Recusa passageira: não marca; a fila reentrega depois de 15 min (contrato f47-7-motivos).
        if (status !== "enviado" && isTransientRefusal(code)) {
          counts.retried++;
          continue;
        }
        if (status === "enviado") counts.sent++;
        else if (status === "recusado") counts.refused++;
        else counts.failed++;
        const { error: markError } = await supabase.rpc(source.mark, {
          p_id: aviso.id,
          p_status: status,
          p_codigo: code,
        });
        if (markError) {
          logEvent("whatsapp_avisos_mark_failed", {
            source: source.name,
            aviso_id: aviso.id,
            error_code: markError.code ?? "unknown",
          });
        }
      }
    }
    result.retorno = await sendReturnReminders(supabase);
    result.link = await sendLinkRequests(supabase);
    result.proposta = await sendProposalLinks(supabase);
    return json({ ok: true, result });
  } catch (error) {
    if (error instanceof HttpError) return json({ ok: false, error: error.code }, error.status);
    logEvent("whatsapp_avisos_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return json({ ok: false, error: "whatsapp_avisos_failed" }, 500);
  }
});
