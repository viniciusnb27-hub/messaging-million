import { serve } from "https://deno.land/std@0.168.0/http/server.ts";
import {
  createServiceClient,
  errorResponse,
  getDeviceCredentials,
  HttpError,
  jsonResponse,
  logEvent,
  requireInternalRequest,
  requirePost,
} from "../_shared/request-security.ts";
import { externalEffectAllowed } from "../_shared/messageDelivery.ts";
import { sendText } from "../_shared/whatsappProvider.ts";
import { sendResendEmail } from "../_shared/email-delivery.ts";
import {
  parseAlertCycle,
  runSystemHealthAlert,
  type SystemHealthAlertDependencies,
} from "../_shared/system-health-alert.ts";

// Scheduler-only (x-eva-internal-secret). With the flag eva.system_health_alerts
// off (default) this only records state transitions and sends nothing.
serve(async (request) => {
  try {
    requirePost(request);
    await requireInternalRequest(request);
    const service = createServiceClient();
    const buildDeps = (rpcName: string): SystemHealthAlertDependencies => ({
      runCycle: async () => {
        const { data, error } = await service.rpc(rpcName);
        if (error) {
          logEvent("system_health_alert_cycle_failed", {
            level: "error",
            reason_code: error.code ?? "rpc_error",
          });
          throw new HttpError(503, "system_health_alert_cycle_unavailable", "Indisponível.");
        }
        return parseAlertCycle(data);
      },
      effectAllowed: (effect) => externalEffectAllowed(service, effect),
      env: (name) => Deno.env.get(name),
      sendWhatsApp: async ({ deviceId, to, text }) => {
        const { data: device, error } = await service
          .from("devices")
          .select("id, provider, instance_name")
          .eq("id", deviceId)
          .maybeSingle();
        if (error || !device?.instance_name)
          throw new HttpError(409, "alert_device_unavailable", "Dispositivo indisponível.");
        const credentials = await getDeviceCredentials(service, deviceId);
        await sendText({ ...device, ...credentials }, to, text, {
          requestTimeoutMs: 10_000,
          presenceDelayMs: 0,
        });
      },
      sendEmail: async ({ to, from, subject, text, idempotencyKey }) => {
        const apiKey = Deno.env.get("RESEND_API_KEY")?.trim();
        if (!apiKey) throw new HttpError(409, "email_provider_unconfigured", "Sem provedor.");
        await sendResendEmail({
          apiKey,
          from,
          to,
          subject,
          text,
          html: `<pre style="font-family:inherit">${text
            .replace(/&/g, "&amp;")
            .replace(/</g, "&lt;")
            .replace(/>/g, "&gt;")}</pre>`,
          idempotencyKey,
        });
      },
      log: (event, context) => logEvent(event, { level: "error", ...context }),
    });
    const result = await runSystemHealthAlert(buildDeps("eva_system_health_alert_cycle"));
    // Chips: alerta ao dono (flag eva.chip_owner_alerts, desligada) e limite aprendido do dia
    // (modo sombra). Falha aqui nunca derruba o alerta de saúde.
    try {
      const chips = await runSystemHealthAlert(buildDeps("eva_chip_owner_alert_cycle"), {
        title: "EVA · chips",
        panelPath: "/devices",
        keyPrefix: "eva-chips",
      });
      if (chips.notified > 0) logEvent("chip_owner_alert_cycle", { notified: chips.notified });
      await service.rpc("eva_chip_learned_limit_cycle");
    } catch (chipError) {
      logEvent("chip_owner_alert_cycle_failed", {
        level: "error",
        reason_code: chipError instanceof HttpError ? chipError.code : "chip_cycle_failed",
      });
    }
    // C-level (F14): limites de gasto e fila de alertas do C-level (o envio é do worker
    // eva-whatsapp-avisos, pela faixa transacional). Nascem desligados por flag no banco; falha
    // aqui nunca derruba o alerta de saúde.
    try {
      await service.rpc("eva_integration_spend_cycle");
      await service.rpc("eva_clevel_alert_cycle");
    } catch (clevelError) {
      logEvent("clevel_alert_cycle_failed", {
        level: "error",
        reason_code: clevelError instanceof HttpError ? clevelError.code : "clevel_cycle_failed",
      });
    }
    // Aquisição (Trem 50): primeiro contato atrasado, pré-requisito, gasto sem lead, passagem sem
    // resposta e resumo diário das 8h. Flags eva.alertas_aquisicao e eva.resumo_diario_dono, desligadas
    // por padrão; falha aqui nunca derruba o alerta de saúde.
    try {
      const { error: acquisitionError } = await service.rpc("eva_aquisicao_alert_cycle");
      if (acquisitionError)
        throw new HttpError(503, "acquisition_alert_cycle_unavailable", "Indisponível.");
    } catch (acquisitionError) {
      logEvent("acquisition_alert_cycle_failed", {
        level: "error",
        reason_code:
          acquisitionError instanceof HttpError
            ? acquisitionError.code
            : "acquisition_cycle_failed",
      });
    }
    if (result.notified > 0)
      logEvent("system_health_alert_cycle", {
        notified: result.notified,
        critical: result.critical,
        sent: result.channels.filter((c) => c.outcome === "sent").length,
      });
    return jsonResponse(request, 200, { ok: true, ...result });
  } catch (error) {
    return errorResponse(request, error);
  }
});
