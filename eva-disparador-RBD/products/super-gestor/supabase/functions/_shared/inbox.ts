import type { SupabaseClient } from "https://esm.sh/@supabase/supabase-js@2.101.1";

export async function persistInbox(
  client: SupabaseClient,
  input: {
    organizationId?: string;
    provider: string;
    eventId: string;
    eventType: string;
    aggregateExternalId?: string;
    occurredAt?: string;
    payload: Record<string, unknown>;
    headers?: Record<string, string>;
  },
): Promise<{ duplicate: boolean; id?: string }> {
  const { data, error } = await client
    .from("integration_inbox")
    .insert({
      organization_id: input.organizationId ?? null,
      provider: input.provider,
      event_id: input.eventId,
      event_type: input.eventType,
      aggregate_external_id: input.aggregateExternalId ?? null,
      occurred_at: input.occurredAt ?? null,
      payload: input.payload,
      headers: input.headers ?? {},
      status: "RECEIVED",
    })
    .select("id")
    .single();

  if (error) {
    if (error.code === "23505") return { duplicate: true };
    throw error;
  }

  return { duplicate: false, id: data.id as string };
}
