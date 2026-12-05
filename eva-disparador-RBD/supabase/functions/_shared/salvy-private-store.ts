// Salvy private-schema operations used by the Edge Functions. Production
// PostgREST exposes only public and graphql_public, so a private-schema query
// answers 406 PGRST106; every read and write here goes through a public,
// service-role-only RPC (migration 20261020230000_eva_salvy_private_rpc).
// No Deno or network imports: the tests use a client double with only `rpc`.

import type { NormalizedSalvyAccount } from "./salvyAutopilot.ts";

// Structural subset of the Supabase client.
export type SalvyRpcClient = {
  rpc: (fn: string, args: Record<string, unknown>) => any;
};

type RpcResult<T> = { data: T | null; error: { code?: string | null } | null };

export class SalvyStoreError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

async function call<T>(
  client: SalvyRpcClient,
  fn: string,
  args: Record<string, unknown>,
): Promise<RpcResult<T>> {
  try {
    return (await client.rpc(fn, args)) as RpcResult<T>;
  } catch {
    return { data: null, error: { code: "rpc_transport_failed" } };
  }
}

export type InventoryRunSummary = {
  runId: string;
  status: string;
  received: number;
  created: number;
  updated: number;
  conflicts: number;
  notSeen: number;
};

export type InventorySyncBegin =
  | { duplicateSnapshot: false; runId: string }
  | ({ duplicateSnapshot: true } & InventoryRunSummary);

export async function beginInventorySync(
  client: SalvyRpcClient,
  snapshotSha256: string,
  triggeredBy: "operator" | "scheduler",
): Promise<InventorySyncBegin> {
  const { data, error } = await call<InventorySyncBegin>(client, "eva_salvy_inventory_sync_begin", {
    p_snapshot_sha256: snapshotSha256,
    p_triggered_by: triggeredBy,
  });
  if (error || !data?.runId)
    throw new SalvyStoreError(
      500,
      "sync_run_persist_failed",
      "Não foi possível iniciar a reconciliação Salvy.",
    );
  return data;
}

export async function finishInventorySync(
  client: SalvyRpcClient,
  input: {
    runId: string;
    accounts: NormalizedSalvyAccount[];
    duplicateProviderResourceIds: string[];
    invalidCount: number;
  },
): Promise<InventoryRunSummary> {
  const { data, error } = await call<InventoryRunSummary>(
    client,
    "eva_salvy_inventory_sync_finish",
    {
      p_run_id: input.runId,
      p_accounts: input.accounts,
      p_duplicate_ids: input.duplicateProviderResourceIds,
      p_invalid_count: input.invalidCount,
    },
  );
  if (error || !data)
    throw new SalvyStoreError(
      500,
      "inventory_upsert_failed",
      "Não foi possível atualizar o inventário Salvy.",
    );
  return data;
}

export type SalvySmsOutcome =
  | "duplicate"
  | "unknown_inventory_item"
  | "activation_session_not_found_or_expired"
  | "sms_received";

export async function recordSalvySms(
  client: SalvyRpcClient,
  input: {
    providerEventId: string;
    eventType: string;
    providerResourceId: string | null;
    verificationCodePresent: boolean;
    payloadRedacted: Record<string, unknown>;
    bodySha256: string;
  },
): Promise<SalvySmsOutcome> {
  const { data, error } = await call<{ outcome: SalvySmsOutcome }>(
    client,
    "eva_salvy_webhook_record_sms",
    {
      p_provider_event_id: input.providerEventId,
      p_event_type: input.eventType,
      p_provider_resource_id: input.providerResourceId,
      p_verification_code_present: input.verificationCodePresent,
      p_payload_redacted: input.payloadRedacted,
      p_body_sha256: input.bodySha256,
    },
  );
  if (error || !data?.outcome)
    throw new SalvyStoreError(503, "webhook_inbox_unavailable", "Inbox Salvy indisponível.");
  return data.outcome;
}

export type ProvisioningRequestState = {
  id: string;
  status: string;
  reconciliation_marker: string;
};

export async function readProvisioningRequestState(
  client: SalvyRpcClient,
  requestId: string,
): Promise<ProvisioningRequestState | null> {
  const { data, error } = await call<ProvisioningRequestState>(
    client,
    "eva_salvy_provision_request_state",
    { p_request_id: requestId },
  );
  if (error)
    throw new SalvyStoreError(
      503,
      "salvy_request_lookup_failed",
      "Pedido Salvy indisponível no momento.",
    );
  return data ?? null;
}

export type ReconnectCandidate = {
  id: string;
  empresa_id: string;
  inventory_item_id: string;
  device_id: string | null;
  inventory_e164: string | null;
  inventory_lifecycle_status: string | null;
  salvy_tenant_enabled: boolean;
};

export async function listReconnectCandidates(
  client: SalvyRpcClient,
  limit = 50,
): Promise<ReconnectCandidate[]> {
  const { data, error } = await call<ReconnectCandidate[]>(
    client,
    "eva_salvy_reconnect_candidates",
    { p_limit: limit },
  );
  if (error)
    throw new SalvyStoreError(503, "allocation_lookup_failed", "Alocações Salvy indisponíveis.");
  return data ?? [];
}

/** True only when this call took the running lease for the device. */
export async function takeReconnectLease(
  client: SalvyRpcClient,
  allocationId: string,
  deviceId: string,
): Promise<boolean> {
  const { data, error } = await call<boolean>(client, "eva_salvy_reconnect_lease", {
    p_allocation_id: allocationId,
    p_device_id: deviceId,
  });
  return !error && data === true;
}

/** Closes the running attempt; false when it could not be recorded. */
export async function finishReconnectAttempt(
  client: SalvyRpcClient,
  allocationId: string,
  deviceId: string,
  result: "succeeded" | "requires_operator",
): Promise<boolean> {
  const { error } = await call<number>(client, "eva_salvy_reconnect_finish", {
    p_allocation_id: allocationId,
    p_device_id: deviceId,
    p_result: result,
  });
  return !error;
}
