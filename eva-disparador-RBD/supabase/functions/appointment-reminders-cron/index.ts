import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.1";
import { deliverTextMessage } from "../_shared/messageDelivery.ts";
import { consultaReminderText } from "../_shared/whatsapp-consulta.ts";
import { reminderFailureOutcome } from "../_shared/appointment-reminder-outcome.ts";
import {
  corsHeaders as buildCorsHeaders,
  getDeviceCredentials,
  handlePreflight,
  HttpError,
  logEvent,
  requireInternalRequest,
} from "../_shared/request-security.ts";

const TZ = "America/Sao_Paulo";

function isBusinessHourBR(date: Date): boolean {
  const formatter = new Intl.DateTimeFormat("en-US", {
    timeZone: TZ,
    weekday: "short",
    hour: "numeric",
    hour12: false,
  });
  const parts = formatter.formatToParts(date);
  const weekday = parts.find((part) => part.type === "weekday")?.value || "";
  const hour = parseInt(parts.find((part) => part.type === "hour")?.value || "0", 10);
  return ["Mon", "Tue", "Wed", "Thu", "Fri"].includes(weekday) && hour >= 8 && hour < 18;
}

function formatBR(iso: string, options: Intl.DateTimeFormatOptions): string {
  return new Intl.DateTimeFormat("pt-BR", { timeZone: TZ, ...options }).format(new Date(iso));
}

serve(async (req) => {
  const corsHeaders = buildCorsHeaders(req);
  const preflight = handlePreflight(req);
  if (preflight) return preflight;

  try {
    await requireInternalRequest(req);
    const supabase = createClient(
      Deno.env.get("SUPABASE_URL")!,
      Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!,
    );
    if (
      Deno.env.get("OUTBOUND_MESSAGES_ENABLED") !== "true" &&
      req.headers.get("x-eva-outbound-enabled") !== "true"
    ) {
      return new Response(JSON.stringify({ ok: true, skipped: "outbound_disabled" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }
    const { data: lease } = await supabase.rpc("acquire_job_lease", {
      p_job_name: "appointment-reminders-cron",
      p_lease_seconds: 290,
    });
    if (!lease) {
      return new Response(JSON.stringify({ ok: true, skipped: "lease_held" }), {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      });
    }

    const now = new Date();
    const businessNow = isBusinessHourBR(now);
    const upper = new Date(now.getTime() + 25 * 60 * 60 * 1000).toISOString();
    const { data: appointments, error } = await supabase
      .from("appointments")
      .select("*")
      .eq("status", "scheduled")
      .gt("start_time", now.toISOString())
      .lt("start_time", upper)
      .order("start_time", { ascending: true });

    if (error) throw error;

    const deviceIds = Array.from(
      new Set(
        (appointments || []).map((appointment: any) => appointment.device_id).filter(Boolean),
      ),
    );
    const deviceMap: Record<string, any> = {};
    if (deviceIds.length) {
      const { data: devices } = await supabase
        .from("devices")
        .select("id, provider, instance_name, status")
        .in("id", deviceIds);
      for (const device of devices || []) deviceMap[device.id] = device;
    }

    let sent = 0;
    let skipped = 0;
    let failed = 0;

    for (const appointment of appointments || []) {
      const startMs = new Date(appointment.start_time).getTime();
      const diffMin = (startMs - now.getTime()) / 60000;
      const device = appointment.device_id ? deviceMap[appointment.device_id] : null;

      if (diffMin <= 120 && diffMin > 0 && appointment.reminder_2h_status === "pending") {
        if (!businessNow) {
          await supabase
            .from("appointments")
            .update({
              reminder_2h_status: "skipped",
              reminder_2h_sent_at: now.toISOString(),
            })
            .eq("id", appointment.id);
          skipped++;
        } else if (device && device.status === "connected") {
          const hour = formatBR(appointment.start_time, {
            hour: "2-digit",
            minute: "2-digit",
          });
          const name = appointment.contact_name
            ? appointment.contact_name.split(" ")[0]
            : "tudo bem";
          const text = `Oi ${name}! Sua consulta é hoje às ${hour}${appointment.clinic_name ? ` na ${appointment.clinic_name}` : ""}. Posso confirmar sua presença? 😊`;
          const outcome = await sendReminderSafely(supabase, appointment, device, text, "2h");
          if (outcome === "sent") {
            await supabase
              .from("appointments")
              .update({
                reminder_2h_status: "sent",
                reminder_2h_sent_at: now.toISOString(),
              })
              .eq("id", appointment.id);
            sent++;
          } else {
            if (outcome === "refused") {
              await supabase
                .from("appointments")
                .update({ reminder_2h_status: "skipped", reminder_2h_sent_at: now.toISOString() })
                .eq("id", appointment.id);
            }
            failed++;
          }
        }
        continue;
      }

      if (diffMin <= 24 * 60 && diffMin > 120 && appointment.reminder_24h_status === "pending") {
        if (!businessNow) continue;
        if (!device || device.status !== "connected") continue;

        const day = formatBR(appointment.start_time, {
          weekday: "long",
          day: "2-digit",
          month: "2-digit",
        });
        const hour = formatBR(appointment.start_time, {
          hour: "2-digit",
          minute: "2-digit",
        });
        const name = appointment.contact_name ? appointment.contact_name.split(" ")[0] : "tudo bem";
        const text = `Oi ${name}! Passando para lembrar do seu atendimento ${day} às ${hour}${appointment.clinic_name ? ` na ${appointment.clinic_name}` : ""}. Está confirmado? 😊`;
        const outcome = await sendReminderSafely(supabase, appointment, device, text, "24h");
        if (outcome === "sent") {
          await supabase
            .from("appointments")
            .update({
              reminder_24h_status: "sent",
              reminder_24h_sent_at: now.toISOString(),
            })
            .eq("id", appointment.id);
          sent++;
        } else {
          if (outcome === "refused") {
            await supabase
              .from("appointments")
              .update({ reminder_24h_status: "skipped", reminder_24h_sent_at: now.toISOString() })
              .eq("id", appointment.id);
          }
          failed++;
        }
      }
    }

    // Lembrete único da consulta por vídeo liberada pelo WhatsApp (flag eva.whatsapp_cadastro_chat).
    let videoReminders = 0;
    if (businessNow) {
      const { data: pending } = await supabase.rpc("eva_whatsapp_consulta_lembrete_claim", {
        p_limit: 20,
      });
      for (const item of (pending as Array<{
        conversation_id: string;
        agent_id: string | null;
        contact_number: string;
        session_url: string;
      }> | null) ?? []) {
        const { data: conv } = await supabase
          .from("conversations")
          .select("device_id")
          .eq("id", item.conversation_id)
          .maybeSingle();
        const { data: device } = conv?.device_id
          ? await supabase
              .from("devices")
              .select("id, provider, instance_name, status")
              .eq("id", conv.device_id)
              .maybeSingle()
          : { data: null };
        if (!device || device.status !== "connected") {
          // Chip fora: o claim volta para a próxima rodada (antes se perdia e o lembrete nunca saía).
          await releaseVideoReminder(supabase, item.conversation_id);
          continue;
        }
        const deliveryClient = supabase as unknown as Parameters<
          typeof deliverTextMessage
        >[0]["service"];
        try {
          const deliveryDevice = {
            ...device,
            ...(await getDeviceCredentials(deliveryClient, device.id)),
          };
          await deliverTextMessage(
            {
              service: deliveryClient,
              device: deliveryDevice,
              conversationId: item.conversation_id,
              agentId: item.agent_id ?? null,
              source: "appointment_reminder",
              transactional: { reason: "lembrete_consulta", origin: "sistema" },
              idempotencyKey: `whatsapp-consulta-reminder:${item.conversation_id}`,
            },
            item.contact_number,
            consultaReminderText(item.session_url),
          );
          videoReminders++;
        } catch (error) {
          // Um lembrete com erro não pode abortar os outros do lote.
          failed++;
          logReminderFailure(error, "video");
          // Só devolve o claim quando a falha aconteceu antes de chamar o provedor (trava ou
          // RPC fora do ar). Erro sem código, timeout ou 5xx pode vir depois de o provedor aceitar,
          // e a faixa transacional não tem idempotência durável: soltar duplicaria o lembrete.
          if (videoReminderFailedBeforeSend(error)) {
            await releaseVideoReminder(supabase, item.conversation_id);
          }
        }
      }
    }

    return new Response(
      JSON.stringify({
        ok: true,
        sent,
        skipped,
        failed,
        videoReminders,
        processed: appointments?.length || 0,
      }),
      {
        headers: { ...corsHeaders, "Content-Type": "application/json" },
      },
    );
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 500;
    logEvent("appointment_reminders_cron_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
      status,
      code: error instanceof HttpError ? error.code : null,
    });
    return new Response(JSON.stringify({ error: "Não foi possível executar os lembretes." }), {
      status,
      headers: { ...corsHeaders, "Content-Type": "application/json" },
    });
  }
});

// Devolve o claim do lembrete de vídeo (20261120100100). Sem a RPC (migration ainda não aplicada)
// ou com erro, só registra: o comportamento volta ao de antes, sem abortar o lote.
async function releaseVideoReminder(
  supabase: Pick<ReturnType<typeof createClient>, "rpc">,
  conversationId: string,
) {
  try {
    const { error } = await supabase.rpc("eva_whatsapp_consulta_lembrete_release", {
      p_conversation_id: conversationId,
    });
    if (error) logReminderFailure(error, "video_release");
  } catch (error) {
    logReminderFailure(error, "video_release");
  }
}

function logReminderFailure(error: unknown, window: string) {
  logEvent("appointment_reminder_item_failed", {
    window,
    error_type: error instanceof Error ? error.name : typeof error,
    status:
      error && typeof error === "object" && "status" in error
        ? Number((error as { status?: unknown }).status) || null
        : null,
  });
}

async function sendReminderSafely(
  ...args: Parameters<typeof sendReminder>
): Promise<"sent" | "refused" | "retry"> {
  try {
    await sendReminder(...args);
    return "sent";
  } catch (error) {
    logReminderFailure(error, args[4]);
    return reminderFailureOutcome(error);
  }
}

async function sendReminder(
  supabase: any,
  appointment: any,
  publicDevice: any,
  text: string,
  window: "2h" | "24h",
) {
  const deliveryDevice = {
    ...publicDevice,
    ...(await getDeviceCredentials(supabase, publicDevice.id)),
  };
  await deliverTextMessage(
    {
      service: supabase,
      device: deliveryDevice,
      conversationId: appointment.conversation_id ?? null,
      agentId: appointment.agent_id ?? null,
      source: "appointment_reminder",
      transactional: { reason: "lembrete_consulta", origin: "sistema" },
      idempotencyKey: `appointment-reminder:${appointment.id}:${window}`,
    },
    appointment.contact_number,
    text,
  );
}

// Falhas de trava antes do envio: kill switch ou dependência fora do ar. Nesses casos o provedor
// não foi chamado e o lembrete pode voltar para a próxima rodada sem risco de sair duas vezes.
function videoReminderFailedBeforeSend(error: unknown): boolean {
  const code =
    error && typeof error === "object" && "code" in error
      ? String((error as Record<string, unknown>).code ?? "")
      : "";
  return code === "external_effect_disabled" || code.endsWith("_unavailable");
}
