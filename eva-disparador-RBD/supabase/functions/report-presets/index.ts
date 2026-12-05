import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  HttpError,
  consumeUserRateLimit,
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import { normalizeEmail, sha256Hex } from "../_shared/email-delivery.ts";

const filterSchema = z.record(z.string(), z.unknown()).default({});
const inputSchema = z.object({
  action: z.enum([
    "list",
    "save",
    "delete",
    "create_share",
    "revoke_share",
    "save_schedule",
    "set_schedule_status",
  ]),
  preset_id: z.string().uuid().optional(),
  share_id: z.string().uuid().optional(),
  schedule_id: z.string().uuid().optional(),
  name: z.string().trim().min(1).max(100).optional(),
  channel: z.enum(["whatsapp", "email"]).optional(),
  filters: filterSchema.optional(),
  expires_in_days: z.number().int().min(1).max(90).optional(),
  cadence: z.enum(["daily", "weekly"]).optional(),
  local_hour: z.number().int().min(0).max(23).optional(),
  weekday: z.number().int().min(0).max(6).optional(),
  schedule_status: z.enum(["active", "paused"]).optional(),
});

type Preset = {
  id: string;
  user_id: string;
  name: string;
  channel: "whatsapp" | "email";
  filters: Record<string, unknown>;
};

function uuidOrNull(value: unknown): string | undefined {
  return typeof value === "string" && /^[0-9a-f]{8}-[0-9a-f-]{27}$/i.test(value)
    ? value
    : undefined;
}

function safeDate(value: unknown): string | undefined {
  if (typeof value !== "string" || !value.trim()) return undefined;
  const parsed = new Date(value);
  if (Number.isNaN(parsed.getTime())) return undefined;
  const maximum = Date.now() + 24 * 60 * 60 * 1000;
  if (parsed.getTime() > maximum) return undefined;
  return parsed.toISOString();
}

function sanitizeFilters(input: Record<string, unknown>, channel: "whatsapp" | "email") {
  const output: Record<string, unknown> = {};
  const period = input.period;
  if (period === "today" || period === "7d" || period === "30d" || period === "custom") {
    output.period = period;
  } else {
    output.period = "30d";
  }
  const from = safeDate(input.from);
  const to = safeDate(input.to);
  if (from) output.from = from;
  if (to) output.to = to;
  const agentId = uuidOrNull(input.agent_id);
  const deviceId = uuidOrNull(input.device_id);
  const campaignId = uuidOrNull(input.campaign_id);
  const empresaId = uuidOrNull(input.empresa_id);
  if (channel === "whatsapp" && empresaId) output.empresa_id = empresaId;
  if (channel === "whatsapp" && agentId) output.agent_id = agentId;
  if (channel === "whatsapp" && deviceId) output.device_id = deviceId;
  if (campaignId) output.campaign_id = campaignId;
  const statuses = Array.isArray(input.statuses)
    ? input.statuses
        .filter((value): value is string => typeof value === "string")
        .map((value) => value.trim().slice(0, 40))
        .filter(Boolean)
        .slice(0, 20)
    : [];
  if (statuses.length) output.statuses = statuses;
  const ddd = typeof input.ddd === "string" ? input.ddd.replace(/\D/g, "").slice(0, 2) : "";
  if (ddd.length === 2) output.ddd = ddd;
  const state = typeof input.state === "string" ? input.state.trim().toUpperCase().slice(0, 8) : "";
  if (state) output.state = state;
  const macroRegion =
    typeof input.macro_region === "string"
      ? input.macro_region.trim().toLowerCase().slice(0, 24)
      : "";
  if (["norte", "nordeste", "centro-oeste", "sudeste", "sul"].includes(macroRegion)) {
    output.macro_region = macroRegion;
  }
  if (
    channel === "email" &&
    (input.category === "marketing" || input.category === "transactional")
  ) {
    output.category = input.category;
  }
  return output;
}

function reportSnapshot(channel: "whatsapp" | "email", payload: unknown) {
  const report = payload && typeof payload === "object" ? (payload as Record<string, unknown>) : {};
  const list = (key: string) => (Array.isArray(report[key]) ? report[key].slice(0, 370) : []);
  return {
    version: 1,
    channel,
    generated_at: new Date().toISOString(),
    summary: report.summary && typeof report.summary === "object" ? report.summary : {},
    daily: list("daily"),
    by_geography: list("by_geography"),
  };
}

function randomToken() {
  return `${crypto.randomUUID().replaceAll("-", "")}${crypto.randomUUID().replaceAll("-", "")}`;
}

function zonedParts(date: Date) {
  const parts = new Intl.DateTimeFormat("en-US", {
    timeZone: "America/Sao_Paulo",
    year: "numeric",
    month: "2-digit",
    day: "2-digit",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  }).formatToParts(date);
  const value = (type: Intl.DateTimeFormatPartTypes) =>
    Number(parts.find((part) => part.type === type)?.value ?? "0");
  return {
    year: value("year"),
    month: value("month"),
    day: value("day"),
    hour: value("hour"),
    minute: value("minute"),
  };
}

function nextRunAt(cadence: "daily" | "weekly", localHour: number, weekday?: number) {
  const local = zonedParts(new Date());
  let candidate = new Date(Date.UTC(local.year, local.month - 1, local.day, localHour, 0, 0));
  const nowPseudo = Date.UTC(local.year, local.month - 1, local.day, local.hour, local.minute, 0);
  if (cadence === "weekly") {
    const targetWeekday = weekday ?? 1;
    const delta = (targetWeekday - candidate.getUTCDay() + 7) % 7;
    candidate = new Date(candidate.getTime() + delta * 86_400_000);
    if (candidate.getTime() <= nowPseudo)
      candidate = new Date(candidate.getTime() + 7 * 86_400_000);
  } else if (candidate.getTime() <= nowPseudo) {
    candidate = new Date(candidate.getTime() + 86_400_000);
  }
  // America/Sao_Paulo has no daylight-saving transition. Keeping the stored
  // timezone explicit lets the database calculate all following occurrences.
  return new Date(candidate.getTime() + 3 * 60 * 60 * 1000).toISOString();
}

async function ownedPreset(
  service: ReturnType<typeof createServiceClient>,
  presetId: string,
  userId: string,
) {
  const { data, error } = await service
    .from("report_presets")
    .select("id, user_id, name, channel, filters")
    .eq("id", presetId)
    .eq("user_id", userId)
    .maybeSingle();
  if (error) throw error;
  if (!data) throw new HttpError(404, "not_found", "Relatório salvo não encontrado.");
  return data as Preset;
}

serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    const service = createServiceClient();
    const userClient = createUserClient(request);

    if (input.action === "list") {
      const { data: ownedPresetRows, error: ownedPresetError } = await service
        .from("report_presets")
        .select("id")
        .eq("user_id", user.id);
      if (ownedPresetError) throw ownedPresetError;
      if (!ownedPresetRows?.length) {
        return jsonResponse(request, 200, { presets: [], shares: [], schedules: [] });
      }
      const [
        { data: presets, error: presetError },
        { data: shares, error: shareError },
        { data: schedules, error: scheduleError },
      ] = await Promise.all([
        service
          .from("report_presets")
          .select("id, name, channel, filters, created_at, updated_at")
          .eq("user_id", user.id)
          .order("updated_at", { ascending: false }),
        service
          .from("report_shares")
          .select("id, preset_id, expires_at, revoked_at, accessed_at, created_at")
          .in(
            "preset_id",
            (await service.from("report_presets").select("id").eq("user_id", user.id)).data?.map(
              (row) => row.id,
            ) ?? [],
          ),
        service
          .from("report_delivery_schedules")
          .select(
            "id, preset_id, cadence, local_hour, weekday, status, next_run_at, last_enqueued_at, last_error",
          )
          .in(
            "preset_id",
            (await service.from("report_presets").select("id").eq("user_id", user.id)).data?.map(
              (row) => row.id,
            ) ?? [],
          ),
      ]);
      if (presetError || shareError || scheduleError)
        throw presetError ?? shareError ?? scheduleError;
      return jsonResponse(request, 200, {
        presets: presets ?? [],
        shares: shares ?? [],
        schedules: schedules ?? [],
      });
    }

    if (input.action === "save") {
      await consumeUserRateLimit(service, user.id, "report_preset_write", 20, 60);
      const name = input.name?.trim();
      const channel = input.channel;
      if (!name || !channel)
        throw new HttpError(400, "invalid_payload", "Nome e canal são obrigatórios.");
      const filters = sanitizeFilters(input.filters ?? {}, channel);
      if (channel === "whatsapp" && !uuidOrNull(filters.empresa_id)) {
        throw new HttpError(
          400,
          "empresa_context_required",
          "Selecione uma operação para salvar este relatório.",
        );
      }
      if (input.preset_id) {
        await ownedPreset(service, input.preset_id, user.id);
        const { data, error } = await service
          .from("report_presets")
          .update({ name, channel, filters })
          .eq("id", input.preset_id)
          .eq("user_id", user.id)
          .select("id, name, channel, filters, updated_at")
          .single();
        if (error) throw error;
        return jsonResponse(request, 200, { preset: data });
      }
      const { data, error } = await service
        .from("report_presets")
        .insert({ user_id: user.id, name, channel, filters })
        .select("id, name, channel, filters, updated_at")
        .single();
      if (error) throw error;
      return jsonResponse(request, 201, { preset: data });
    }

    if (input.action === "delete") {
      const presetId = input.preset_id;
      if (!presetId) throw new HttpError(400, "invalid_payload", "Relatório salvo é obrigatório.");
      await ownedPreset(service, presetId, user.id);
      const { error } = await service
        .from("report_presets")
        .delete()
        .eq("id", presetId)
        .eq("user_id", user.id);
      if (error) throw error;
      return jsonResponse(request, 200, { deleted: true });
    }

    if (input.action === "create_share") {
      const presetId = input.preset_id;
      if (!presetId) throw new HttpError(400, "invalid_payload", "Relatório salvo é obrigatório.");
      await consumeUserRateLimit(service, user.id, "report_share_create", 10, 60);
      const preset = await ownedPreset(service, presetId, user.id);
      const rpc =
        preset.channel === "email" ? "get_email_operational_report" : "get_operational_report";
      const empresaId = uuidOrNull(preset.filters.empresa_id);
      if (preset.channel === "whatsapp" && !empresaId) {
        throw new HttpError(
          409,
          "empresa_context_required",
          "Este relatório salvo não possui uma operação válida.",
        );
      }
      const { data: payload, error: reportError } = await userClient.rpc(
        rpc,
        preset.channel === "email"
          ? { p_filters: preset.filters }
          : { p_empresa_id: empresaId, p_filters: preset.filters },
      );
      if (reportError) throw reportError;
      const token = randomToken();
      const expiresAt = new Date(
        Date.now() + (input.expires_in_days ?? 30) * 86_400_000,
      ).toISOString();
      const { data, error } = await service
        .from("report_shares")
        .insert({
          preset_id: preset.id,
          token_hash: await sha256Hex(token),
          snapshot: reportSnapshot(preset.channel, payload),
          expires_at: expiresAt,
        })
        .select("id, expires_at")
        .single();
      if (error) throw error;
      logEvent("report_share_created", {
        user_id: user.id,
        preset_id: preset.id,
        share_id: data.id,
      });
      return jsonResponse(request, 201, { share: data, token });
    }

    if (input.action === "revoke_share") {
      const shareId = input.share_id;
      if (!shareId) throw new HttpError(400, "invalid_payload", "Compartilhamento é obrigatório.");
      const { error } = await service
        .from("report_shares")
        .update({ revoked_at: new Date().toISOString() })
        .eq("id", shareId)
        .in(
          "preset_id",
          (await service.from("report_presets").select("id").eq("user_id", user.id)).data?.map(
            (row) => row.id,
          ) ?? [],
        );
      if (error) throw error;
      return jsonResponse(request, 200, { revoked: true });
    }

    if (input.action === "save_schedule") {
      await consumeUserRateLimit(service, user.id, "report_schedule_write", 10, 60);
      const presetId = input.preset_id;
      const cadence = input.cadence;
      const localHour = input.local_hour;
      if (!presetId || !cadence || localHour === undefined) {
        throw new HttpError(400, "invalid_payload", "Agendamento incompleto.");
      }
      if (cadence === "weekly" && input.weekday === undefined) {
        throw new HttpError(400, "invalid_payload", "Dia da semana é obrigatório.");
      }
      await ownedPreset(service, presetId, user.id);
      const recipientEmail = normalizeEmail(user.email ?? "");
      if (!recipientEmail)
        throw new HttpError(409, "account_email_missing", "A conta não tem e-mail válido.");
      const { data, error } = await service
        .from("report_delivery_schedules")
        .insert({
          preset_id: presetId,
          recipient_email: recipientEmail,
          cadence,
          local_hour: localHour,
          weekday: cadence === "weekly" ? input.weekday : null,
          timezone: "America/Sao_Paulo",
          next_run_at: nextRunAt(cadence, localHour, input.weekday),
        })
        .select("id, preset_id, cadence, local_hour, weekday, status, next_run_at")
        .single();
      if (error) throw error;
      return jsonResponse(request, 201, { schedule: data });
    }

    const scheduleId = input.schedule_id;
    const scheduleStatus = input.schedule_status;
    if (!scheduleId || !scheduleStatus) {
      throw new HttpError(400, "invalid_payload", "Agendamento e estado são obrigatórios.");
    }
    const { data: schedule, error: scheduleError } = await service
      .from("report_delivery_schedules")
      .select("id, preset_id, cadence, local_hour, weekday")
      .eq("id", scheduleId)
      .maybeSingle();
    if (scheduleError) throw scheduleError;
    if (!schedule) throw new HttpError(404, "not_found", "Agendamento não encontrado.");
    await ownedPreset(service, schedule.preset_id, user.id);
    const { error } = await service
      .from("report_delivery_schedules")
      .update({
        status: scheduleStatus,
        ...(scheduleStatus === "active"
          ? {
              next_run_at: nextRunAt(
                schedule.cadence,
                schedule.local_hour,
                schedule.weekday ?? undefined,
              ),
              last_error: null,
            }
          : {}),
      })
      .eq("id", scheduleId);
    if (error) throw error;
    return jsonResponse(request, 200, { updated: true });
  } catch (error) {
    logEvent("report_presets_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
