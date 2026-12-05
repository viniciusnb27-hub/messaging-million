// Private-schema reads of chip-pipeline, integration-connection-check and
// integration-readiness. Production PostgREST exposes only public and
// graphql_public, so a private-schema query answers 406 PGRST106; each read here
// is a public, service-role-only RPC (migration
// 20261020230100_eva_chip_integracoes_private_rpc). No Deno or network imports:
// the tests use a client double with only `rpc`.

// Structural subset of the Supabase client.
export type PrivateRpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => any;
};

type RpcResult<T> = { data: T | null; error: unknown };

async function call<T>(
  client: PrivateRpcClient,
  fn: string,
  args: Record<string, unknown>,
): Promise<RpcResult<T>> {
  try {
    return (await client.rpc(fn, args)) as RpcResult<T>;
  } catch {
    return { data: null, error: { code: "rpc_transport_failed" } };
  }
}

/**
 * The Salvy number of the pipeline run, used only as the pairing hint.
 * `error` is a safe code for the log; without a number the pairing falls back
 * to the QR code exactly as before.
 */
export async function chipPipelineInventoryPhone(
  client: PrivateRpcClient,
  inventoryItemId: string,
): Promise<{ phone: string | undefined; error: string | null }> {
  const { data, error } = await call<string>(client, "eva_chip_pipeline_inventory_phone", {
    p_inventory_item_id: inventoryItemId,
  });
  if (error) return { phone: undefined, error: "chip_pipeline_phone_lookup_failed" };
  return { phone: typeof data === "string" && data ? data : undefined, error: null };
}

export type LastEvent = { at: string | null; available: boolean };
export type PrivateWebhookReceipts = { asaas: LastEvent; salvy: LastEvent; lsx: LastEvent };

const UNAVAILABLE: LastEvent = { at: null, available: false };

function lastEvent(value: unknown): LastEvent {
  if (!value || typeof value !== "object") return UNAVAILABLE;
  const row = value as { at?: unknown; available?: unknown };
  if (row.available !== true) return UNAVAILABLE;
  return { at: typeof row.at === "string" ? row.at : null, available: true };
}

/** Newest Asaas, Salvy and LSX webhook receipt times; timestamps only. */
export async function privateWebhookReceipts(
  client: PrivateRpcClient,
  empresaId: string,
): Promise<PrivateWebhookReceipts> {
  const { data, error } = await call<Record<string, unknown>>(
    client,
    "eva_integration_private_webhook_receipts",
    { p_empresa_id: empresaId },
  );
  if (error || !data) return { asaas: UNAVAILABLE, salvy: UNAVAILABLE, lsx: UNAVAILABLE };
  return {
    asaas: lastEvent(data.asaas),
    salvy: lastEvent(data.salvy),
    lsx: lastEvent(data.lsx),
  };
}

export type PublicDataRuntimeRows = {
  provenance: Array<Record<string, unknown>>;
  cache: Array<Record<string, unknown>>;
};

/** Public-data receipts and cache rows of one operation, or null when unreadable. */
export async function publicDataRuntimeRows(
  client: PrivateRpcClient,
  empresaId: string,
): Promise<PublicDataRuntimeRows | null> {
  const { data, error } = await call<{ provenance?: unknown; cache?: unknown }>(
    client,
    "eva_public_data_runtime_rows",
    { p_empresa_id: empresaId },
  );
  if (error || !data) return null;
  return {
    provenance: Array.isArray(data.provenance) ? data.provenance : [],
    cache: Array.isArray(data.cache) ? data.cache : [],
  };
}
