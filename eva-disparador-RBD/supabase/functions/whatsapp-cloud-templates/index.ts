import {
  createServiceClient,
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";
import {
  listMetaTemplates,
  normalizeMetaTemplateRows,
} from "../_shared/providers/whatsapp-meta-cloud.ts";
import {
  listSenderTemplates,
  messagingMillionConfigFromEnv,
} from "../_shared/providers/messaging-million.ts";
import { ADS_CREDENTIAL_NAMES, adsEnv } from "../_shared/ads-credentials.ts";

const schema = z.object({ empresa_id: z.string().uuid() }).strict();

/**
 * Sincroniza a lista de templates (HSM) e o status de aprovação do número oficial. Só leitura
 * na Meta. Só o dono C-Level, com a flag eva.whatsapp_cloud ligada (a RPC confere os dois). O
 * token fica no servidor (segredo WHATSAPP_CLOUD_ACCESS_TOKEN); o navegador recebe só a
 * contagem.
 *
 * Várias BMs: a WABA que tem número com BM informada é lida pelo Messaging Million, que guarda
 * o token de cada BM (a Eva não guarda). As outras seguem pelo segredo de sempre.
 */
Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, schema);
    const userClient = createUserClient(request);

    const { data: targets, error: targetsError } = await userClient.rpc(
      "eva_whatsapp_official_sync_targets",
      { p_empresa_id: input.empresa_id },
    );
    if (targetsError) {
      throw targetsError.message?.includes("official_whatsapp_disabled")
        ? new HttpError(409, "official_whatsapp_disabled", "WhatsApp oficial desligado.")
        : new HttpError(403, "forbidden", "Só o dono C-Level sincroniza os templates.");
    }
    const wabaIds = Array.isArray(targets) ? targets.filter((id) => typeof id === "string") : [];
    if (wabaIds.length === 0) {
      return jsonResponse(request, 200, { ok: true, synced: 0, accounts: 0 });
    }

    // WABAs de BM lidas pelo Messaging Million (sem a migration, a lista fica vazia).
    const viaBm = new Map<string, string>();
    const { data: bmSenders } = await userClient.rpc("eva_whatsapp_official_sync_senders", {
      p_empresa_id: input.empresa_id,
    });
    for (const row of Array.isArray(bmSenders) ? bmSenders : []) {
      const typed = (row ?? {}) as { wabaId?: unknown; phoneNumberId?: unknown };
      if (typeof typed.wabaId === "string" && typeof typed.phoneNumberId === "string") {
        viaBm.set(typed.wabaId, typed.phoneNumberId);
      }
    }
    let messaging = null;
    try {
      messaging = messagingMillionConfigFromEnv((name) => Deno.env.get(name));
    } catch {
      messaging = null;
    }

    const service = createServiceClient();
    let synced = 0;
    let accessToken: string | undefined;
    for (const wabaId of wabaIds) {
      const phoneNumberId = viaBm.get(wabaId);
      if (phoneNumberId && messaging) {
        const rows = await listSenderTemplates(messaging, phoneNumberId);
        if (!rows) {
          throw new HttpError(
            502,
            "meta_templates_unavailable",
            "O Messaging Million não devolveu os templates.",
          );
        }
        const { data, error } = await service.rpc("eva_whatsapp_official_templates_upsert", {
          p_empresa_id: input.empresa_id,
          p_waba_id: wabaId,
          p_templates: normalizeMetaTemplateRows(rows),
        });
        if (error) throw error;
        synced += Number(data ?? 0);
        continue;
      }
      if (accessToken === undefined) {
        const { env } = await adsEnv({
          empresaId: input.empresa_id,
          names: ADS_CREDENTIAL_NAMES.whatsapp_cloud,
        });
        accessToken = env("WHATSAPP_CLOUD_ACCESS_TOKEN")?.trim() ?? "";
      }
      if (!accessToken) {
        throw new HttpError(
          409,
          "official_whatsapp_not_configured",
          "Segredo WHATSAPP_CLOUD_ACCESS_TOKEN não configurado.",
        );
      }
      const templates = await listMetaTemplates({
        accessToken,
        wabaId,
        graphVersion: Deno.env.get("WHATSAPP_CLOUD_GRAPH_VERSION") ?? undefined,
      }).catch(() => {
        throw new HttpError(502, "meta_templates_unavailable", "A Meta não devolveu os templates.");
      });
      const { data, error } = await service.rpc("eva_whatsapp_official_templates_upsert", {
        p_empresa_id: input.empresa_id,
        p_waba_id: wabaId,
        p_templates: templates,
      });
      if (error) throw error;
      synced += Number(data ?? 0);
    }
    return jsonResponse(request, 200, { ok: true, synced, accounts: wabaIds.length });
  } catch (error) {
    return errorResponse(request, error);
  }
});
