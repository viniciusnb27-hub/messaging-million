import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  HttpError,
  createServiceClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";

type ReportSchedule = {
  id: string;
  preset_id: string;
  recipient_email: string;
  next_run_at: string;
  claim_token: string | null;
};

type ReportPreset = {
  id: string;
  user_id: string;
  name: string;
  channel: "whatsapp" | "email";
  filters: Record<string, unknown>;
};

type ReportSummary = Record<string, unknown>;
type ReportSnapshot = {
  summary?: ReportSummary;
  by_campaign?: Array<Record<string, unknown>>;
  by_geography?: Array<Record<string, unknown>>;
};

function uuidOrNull(value: unknown): string | null {
  return typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(value) ? value : null;
}

function outboundEnabled(request: Request): boolean {
  return request.headers.get("x-eva-email-outbound-enabled") === "true";
}

function publicAppUrl(): string {
  const value = Deno.env.get("EVA_PUBLIC_APP_URL")?.trim().replace(/\/+$/, "");
  if (!value || !/^https:\/\//i.test(value)) {
    throw new HttpError(503, "email_public_url_unconfigured", "Public app URL is unavailable.");
  }
  return value;
}

function html(value: unknown): string {
  return String(value ?? "")
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

function numeric(summary: ReportSummary | undefined, key: string): number {
  const value = Number(summary?.[key] ?? 0);
  return Number.isFinite(value) ? value : 0;
}

function buildReportEmail(preset: ReportPreset, snapshot: ReportSnapshot, appUrl: string) {
  const summary = snapshot.summary ?? {};
  const metrics =
    preset.channel === "email"
      ? [
          ["Aceitos", numeric(summary, "prospected")],
          ["Entregues", numeric(summary, "delivered")],
          ["Bounces", numeric(summary, "bounced")],
          ["Sem confirmação", numeric(summary, "delivery_unknown")],
        ]
      : [
          ["Prospectados", numeric(summary, "prospected")],
          ["Respostas", numeric(summary, "replies")],
          ["Taxa de resposta", `${numeric(summary, "reply_rate")}%`],
          ["Contas criadas", numeric(summary, "clinic_accounts")],
        ];
  const cards = metrics
    .map(
      ([label, value]) =>
        `<td style="padding:12px;border:1px solid #dbe5ef"><strong>${html(value)}</strong><br><span style="color:#475569">${html(label)}</span></td>`,
    )
    .join("");
  const reportUrl = `${appUrl}/reports?preset=${encodeURIComponent(preset.id)}`;
  const text = [
    `EVA — ${preset.name}`,
    ...metrics.map(([label, value]) => `${label}: ${value}`),
    `Abrir relatório: ${reportUrl}`,
  ].join("\n");
  const content = `<!doctype html><html lang="pt-BR"><body style="margin:0;padding:24px;background:#f5f9fc;color:#102a43;font-family:Arial,sans-serif"><main style="max-width:680px;margin:0 auto;background:#fff;border:1px solid #dbe5ef;border-radius:18px;padding:28px"><p style="margin:0;color:#008fa7;font-size:12px;font-weight:700;letter-spacing:.12em">RELATÓRIO OPERACIONAL</p><h1 style="margin:12px 0 8px;font-size:24px">${html(preset.name)}</h1><p style="margin:0 0 22px;color:#475569">Resumo agendado, sem dados individuais de contatos.</p><table role="presentation" style="width:100%;border-collapse:collapse"><tr>${cards}</tr></table><p style="margin:24px 0 0"><a href="${html(reportUrl)}" style="display:inline-block;border-radius:999px;background:#00a5bd;color:#fff;padding:12px 18px;text-decoration:none;font-weight:700">Abrir relatório no EVA</a></p><p style="margin:20px 0 0;color:#64748b;font-size:12px">Este é um aviso operacional enviado ao titular da conta. Nenhum destinatário, telefone ou conteúdo de conversa é incluído.</p></main></body></html>`;
  return {
    subject: `EVA — resumo operacional: ${preset.name}`.slice(0, 250),
    html: content,
    text,
  };
}

async function complete(
  service: ReturnType<typeof createServiceClient>,
  schedule: ReportSchedule,
  success: boolean,
  error?: string,
) {
  if (!schedule.claim_token) return;
  const { error: completeError } = await service.rpc("complete_report_delivery_schedule", {
    p_schedule_id: schedule.id,
    p_worker_id: schedule.claim_token,
    p_success: success,
    p_error: error ?? null,
  });
  if (completeError) throw completeError;
}

async function processSchedule(
  service: ReturnType<typeof createServiceClient>,
  schedule: ReportSchedule,
  appUrl: string,
) {
  if (!schedule.claim_token) return { schedule_id: schedule.id, outcome: "claim_lost" };
  const { data: preset, error: presetError } = await service
    .from("report_presets")
    .select("id, user_id, name, channel, filters")
    .eq("id", schedule.preset_id)
    .maybeSingle();
  if (presetError) throw presetError;
  if (!preset) throw new HttpError(404, "report_preset_missing", "Report preset is unavailable.");

  const typedPreset = preset as ReportPreset;
  const empresaId = uuidOrNull(typedPreset.filters.empresa_id);
  if (typedPreset.channel === "whatsapp" && !empresaId) {
    throw new HttpError(
      409,
      "empresa_context_required",
      "Scheduled WhatsApp report has no valid empresa scope.",
    );
  }
  const { data: snapshot, error: snapshotError } = await service.rpc(
    "get_scheduled_report_snapshot",
    typedPreset.channel === "email"
      ? {
          p_user_id: typedPreset.user_id,
          p_channel: typedPreset.channel,
          p_filters: typedPreset.filters,
        }
      : {
          p_user_id: typedPreset.user_id,
          p_channel: typedPreset.channel,
          p_filters: typedPreset.filters,
          p_empresa_id: empresaId,
        },
  );
  if (snapshotError) throw snapshotError;

  const content = buildReportEmail(typedPreset, (snapshot ?? {}) as ReportSnapshot, appUrl);
  const idempotencyKey = `report:${schedule.id}:${schedule.next_run_at}`;
  const { error: outboxError } = await service.from("email_delivery_outbox").upsert(
    {
      user_id: typedPreset.user_id,
      category: "report",
      recipient_email: schedule.recipient_email,
      subject: content.subject,
      html_content: content.html,
      text_content: content.text,
      idempotency_key: idempotencyKey,
      next_attempt_at: new Date().toISOString(),
    },
    { onConflict: "idempotency_key", ignoreDuplicates: true },
  );
  if (outboxError) throw outboxError;
  await complete(service, schedule, true);
  return { schedule_id: schedule.id, outcome: "queued" };
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireInternalRequest(request);
    if (!outboundEnabled(request)) {
      return jsonResponse(request, 423, {
        error: { code: "email_outbound_disabled", message: "E-mail delivery is disabled." },
      });
    }
    const service = createServiceClient();
    const workerId = crypto.randomUUID();
    const { data, error } = await service.rpc("claim_report_delivery_schedules", {
      p_limit: 10,
      p_worker_id: workerId,
    });
    if (error) throw error;
    const outcomes = [];
    for (const value of data ?? []) {
      const schedule = value as ReportSchedule;
      try {
        outcomes.push(await processSchedule(service, schedule, publicAppUrl()));
      } catch (error) {
        await complete(
          service,
          schedule,
          false,
          error instanceof Error ? error.name : "report_delivery_failed",
        );
        outcomes.push({ schedule_id: schedule.id, outcome: "failed" });
        logEvent("report_delivery_schedule_failed", {
          schedule_id: schedule.id,
          error_type: error instanceof Error ? error.name : typeof error,
        });
      }
    }
    return jsonResponse(request, 200, { processed: outcomes.length, outcomes });
  } catch (error) {
    logEvent("report_delivery_worker_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
