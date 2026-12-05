// Dedupe e efeitos do evento do Resend, sem imports de runtime (testável com cliente falso).
// O evento é gravado antes dos efeitos; se um efeito falha, a linha é apagada para o reenvio do
// Resend reprocessar. Se nem o delete grava, o evento fica marcado como processado sem efeito:
// isso é registrado em log (alerta) e o erro original sobe (5xx).
export type EventsClient = {
  from(table: "email_delivery_events"): {
    upsert(
      record: ResendEventRecord,
      options: { onConflict: string; ignoreDuplicates: boolean },
    ): { select(columns: string): PromiseLike<{ data: unknown; error: unknown }> };
    delete(): { eq(column: string, value: string): PromiseLike<{ error: unknown }> };
  };
};

export type ResendEventRecord = {
  outbox_id: string;
  provider_event_id: string;
  event_type: string;
  occurred_at: string;
  detail: Record<string, unknown>;
};

export async function recordAndApplyResendEvent(
  service: EventsClient,
  record: ResendEventRecord,
  applyEffects: () => Promise<void>,
  log: (event: string, fields: Record<string, unknown>) => void,
): Promise<"duplicate" | "accepted"> {
  const { data: inserted, error: insertError } = await service
    .from("email_delivery_events")
    .upsert(record, { onConflict: "provider_event_id", ignoreDuplicates: true })
    .select("id");
  if (insertError) throw insertError;
  const rows = (inserted ?? []) as Array<{ id: string }>;
  if (rows.length === 0) return "duplicate";
  try {
    await applyEffects();
  } catch (effectError) {
    const { error: deleteError } = await service
      .from("email_delivery_events")
      .delete()
      .eq("id", rows[0].id);
    if (deleteError) {
      log("resend_webhook_dedupe_release_failed", {
        outbox_id: record.outbox_id,
        event_type: record.event_type,
        error_type: deleteError instanceof Error ? deleteError.name : typeof deleteError,
      });
    }
    throw effectError;
  }
  return "accepted";
}
