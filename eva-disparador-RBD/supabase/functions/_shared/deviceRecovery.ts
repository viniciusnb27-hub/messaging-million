// When a chip reports "connected" again (webhook, Conectar, Atualizar status),
// campaigns that paused only because no healthy chip was left resume on their
// own. The decision lives in the database RPC; this helper only calls it and
// never fails the caller: a missing RPC (deploy before the migration) or a
// transient error is logged and ignored.
// No import of request-security here: that module pulls Deno-only URLs and
// this helper must stay loadable by the vitest suite.
function logEvent(event: string, context: Record<string, unknown> = {}): void {
  console.log(JSON.stringify({ event, ...context }));
}

export type DeviceRecoveryClient = {
  rpc: (
    fn: string,
    args: Record<string, unknown>,
  ) => PromiseLike<{ data: unknown; error: { code?: string; message?: string } | null }>;
};

export type DeviceRecoveryReceipt = {
  resumedCampaigns: number;
  skipped?: "rpc_missing" | "rpc_error";
};

export async function resumeCampaignsAfterDeviceRecovery(
  client: DeviceRecoveryClient,
  deviceId: string,
): Promise<DeviceRecoveryReceipt> {
  try {
    const { data, error } = await client.rpc("eva_blast_resume_after_device_recovery", {
      p_device_id: deviceId,
    });
    if (error) {
      const missing = error.code === "PGRST202" || error.code === "42883";
      logEvent("blast_resume_after_device_recovery_unavailable", {
        device_id: deviceId,
        code: error.code ?? null,
        missing,
      });
      return { resumedCampaigns: 0, skipped: missing ? "rpc_missing" : "rpc_error" };
    }
    const resumed = Number((data as { resumedCampaigns?: unknown } | null)?.resumedCampaigns ?? 0);
    if (resumed > 0) {
      logEvent("blast_resumed_after_device_recovery", { device_id: deviceId, resumed });
    }
    return { resumedCampaigns: Number.isFinite(resumed) ? resumed : 0 };
  } catch (caught) {
    logEvent("blast_resume_after_device_recovery_unavailable", {
      device_id: deviceId,
      error_type: caught instanceof Error ? caught.name : typeof caught,
    });
    return { resumedCampaigns: 0, skipped: "rpc_error" };
  }
}
