import { serviceClient } from "../_shared/supabase.ts";
import {
  createHealthHandler,
  type IntegrationHealthRow,
  type SchedulerHealthSummary,
} from "./handler.ts";

// Público só com resposta mínima; detalhe exige HEALTH_CHECK_SECRET (L8).
Deno.serve(
  createHealthHandler({
    env: Deno.env,
    async loadIntegrations() {
      const { data, error } = await serviceClient()
        .from("integration_connections")
        .select("provider, mode, status, last_health_check_at, last_error")
        .order("provider");
      if (error) throw error;
      return (data ?? []) as IntegrationHealthRow[];
    },
    async loadScheduler() {
      const { data, error } = await serviceClient().rpc("scheduler_health_summary");
      if (error) throw error;
      return (data ?? {}) as SchedulerHealthSummary;
    },
  }),
);
