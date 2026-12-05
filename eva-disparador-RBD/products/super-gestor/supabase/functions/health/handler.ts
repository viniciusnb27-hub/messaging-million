// Health público (frente L8): sem segredo, só {status:"ok"} e a hora, sem ir
// ao banco. Com "Authorization: Bearer <HEALTH_CHECK_SECRET>", devolve o
// estado das integrações. Sem HEALTH_CHECK_SECRET configurado, o detalhe fica
// sempre fechado.
//
// Frente L24: com o segredo, também devolve "scheduler" (contagens de
// public.scheduler_health_summary: fila de falhas e rotinas atrasadas), lido
// por scripts/super-gestor-healthcheck.sh. Só números, sem dado pessoal.
//
// Arquivo sem imports remotos para os testes rodarem sem rede.
import { jsonResponse, requestId } from "../_shared/http.ts";
import { constantTimeEqual } from "../_shared/hmac.ts";

export type IntegrationHealthRow = {
  provider: string;
  mode: string;
  status: string;
  last_health_check_at: string | null;
  last_error: string | null;
};

export type SchedulerHealthSummary = Record<string, number | string | null>;

export type HealthDependencies = {
  env: { get(name: string): string | undefined };
  loadIntegrations: () => Promise<IntegrationHealthRow[]>;
  loadScheduler?: () => Promise<SchedulerHealthSummary>;
  now?: () => Date;
};

async function digest(value: string): Promise<string> {
  const bytes = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(bytes), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

export async function hasHealthSecret(
  request: Request,
  secret: string | undefined,
): Promise<boolean> {
  if (!secret) return false;
  const header = request.headers.get("authorization") ?? "";
  if (!header.startsWith("Bearer ")) return false;
  // Compara digests de tamanho fixo para não depender do tamanho do segredo.
  return constantTimeEqual(await digest(header.slice(7)), await digest(secret));
}

const noStore = { "cache-control": "no-store" };

export function createHealthHandler(dependencies: HealthDependencies) {
  const now = dependencies.now ?? (() => new Date());
  return async (request: Request): Promise<Response> => {
    const id = requestId(request);
    if (request.method === "OPTIONS") return jsonResponse({}, 204);
    if (request.method !== "GET" && request.method !== "POST") {
      return jsonResponse({ error: "method_not_allowed" }, 405);
    }

    const timestamp = now().toISOString();
    if (!(await hasHealthSecret(request, dependencies.env.get("HEALTH_CHECK_SECRET")))) {
      return jsonResponse({ status: "ok", timestamp }, 200, noStore);
    }

    try {
      const integrations = await dependencies.loadIntegrations();
      const scheduler = dependencies.loadScheduler ? await dependencies.loadScheduler() : undefined;
      return jsonResponse(
        {
          status: integrations.every((item) => item.status === "HEALTHY") ? "healthy" : "degraded",
          integrations,
          ...(scheduler ? { scheduler } : {}),
          timestamp,
          requestId: id,
        },
        200,
        noStore,
      );
    } catch {
      return jsonResponse({ status: "degraded", timestamp, requestId: id }, 503, noStore);
    }
  };
}
