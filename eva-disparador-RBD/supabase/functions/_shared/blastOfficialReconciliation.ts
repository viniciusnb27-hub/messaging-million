import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  lookupOfficialMessages,
  officialStatusFromMessagingMillion,
  type MessagingMillionConfig,
} from "./providers/messaging-million.ts";

const RECONCILE_AFTER_MS = 15 * 60_000;
const RECONCILE_BATCH = 200;
const PENDING_STATUSES = ["queued", "accepted", "sent", "unknown"];

export type OfficialReconciliationResult = {
  checked: number;
  changed: number;
  failed: number;
  campaignIds: string[];
};

/**
 * Confere entregas já enfileiradas, inclusive de campanhas concluídas ou pausadas e fora da
 * janela de envio. Isto só lê o MM e grava recibos: nunca enfileira uma mensagem nova.
 * A marca de consulta é separada da marca de status e avança também quando o MM ainda está
 * em ACCEPTED ou omite um id. Isso não confirma entrega: evita que o primeiro lote sem
 * recibo impeça a conferência dos demais. Uma falha de transporte não avança a marca.
 */
export async function reconcileOfficialStatuses(
  client: SupabaseClient,
  messaging: MessagingMillionConfig,
  now = new Date(),
): Promise<OfficialReconciliationResult> {
  const result: OfficialReconciliationResult = {
    checked: 0,
    changed: 0,
    failed: 0,
    campaignIds: [],
  };
  const cutoff = new Date(now.getTime() - RECONCILE_AFTER_MS).toISOString();
  const { data, error } = await client
    .from("blast_contacts")
    .select("official_message_id, campaign_id")
    .not("official_message_id", "is", null)
    .in("official_status", PENDING_STATUSES)
    .or(`official_checked_at.is.null,official_checked_at.lt.${cutoff}`)
    .order("official_checked_at", { ascending: true, nullsFirst: true })
    .order("id", { ascending: true })
    .limit(RECONCILE_BATCH);
  if (error) return { ...result, failed: 1 };
  if (!data?.length) return result;

  const contacts = new Map<string, string>();
  for (const value of data as unknown[]) {
    if (!value || typeof value !== "object") continue;
    const row = value as Record<string, unknown>;
    if (typeof row.official_message_id === "string" && typeof row.campaign_id === "string") {
      contacts.set(row.official_message_id, row.campaign_id);
    }
  }
  const statuses = await lookupOfficialMessages(messaging, [...contacts.keys()]);
  if (!statuses) return { ...result, failed: 1 };

  const byId = new Map(statuses.map((message) => [message.id, message]));
  const campaigns = new Set<string>();
  for (const [messageId, campaignId] of contacts) {
    const message = byId.get(messageId);
    const status = message ? officialStatusFromMessagingMillion(message.status) : null;
    if (!message || !status) {
      result.failed += 1;
      continue;
    }
    const { data: updated, error: updateError } = await client.rpc(
      "eva_blast_official_record_status",
      {
        p_message_id: message.id,
        p_status: status,
        p_error: message.lastErrorCode,
      },
    );
    if (updateError) {
      result.failed += 1;
      continue;
    }
    result.changed += Number(updated ?? 0);
    campaigns.add(campaignId);
  }
  const checkedIds = [...contacts.keys()];
  if (checkedIds.length > 0) {
    const { error: checkedError } = await client
      .from("blast_contacts")
      .update({ official_checked_at: now.toISOString() })
      .in("official_message_id", checkedIds);
    if (checkedError) result.failed += 1;
  }
  result.checked = checkedIds.length;
  result.campaignIds = [...campaigns];
  return result;
}
