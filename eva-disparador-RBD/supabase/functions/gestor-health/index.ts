import { gestorServe } from "../_shared/gestor/serve.ts";
import { serviceClient } from "../_shared/gestor/supabase.ts";
import {
  createHealthHandler,
  type IntegrationHealthRow,
  type SchedulerHealthSummary,
} from "./handler.ts";

// Público só com resposta mínima; detalhe exige GESTOR_HEALTH_CHECK_SECRET (L8).
gestorServe(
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
