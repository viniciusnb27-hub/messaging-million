import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";

type SalvyNumber = {
  id?: string;
  status?: string;
  canceledAt?: string | null;
  cancelReason?: string | null;
};

class HttpError extends Error {
  constructor(
    readonly status: number,
    readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

const SALVY_BASE_URL = "https://api.salvy.com.br/api/v2/virtual-phone-accounts";
const lifecycleByProviderStatus: Record<
  string,
  "activation_pending" | "active" | "quarantined" | "cancelled"
> = {
  pending: "activation_pending",
  active: "active",
  blocked: "quarantined",
  canceled: "cancelled",
};

function env(name: string): string {
  const value = Deno.env.get(name)?.trim();
  if (!value) throw new HttpError(500, "missing_configuration", `Missing ${name}.`);
  return value;
}

function db() {
  return createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
}

function json(status: number, body: unknown): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8" },
  });
}

async function requireInternal(request: Request): Promise<void> {
  const secret = request.headers.get("x-eva-internal-secret")?.trim();
  if (!secret || secret.length < 32 || secret.length > 256)
    throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
  const service = db();
  const { data, error } = await service.rpc("verify_internal_request_secret_for_service", {
    p_secret: secret,
  });
  if (error)
    throw new HttpError(503, "internal_authentication_unavailable", "Autenticação indisponível.");
  if (data !== true)
    throw new HttpError(401, "unauthorized_internal_request", "Credencial interna inválida.");
}

async function salvyEffectMode(service: ReturnType<typeof db>): Promise<string> {
  const { data, error } = await service.rpc("eva_external_effect_mode", { p_effect: "salvy" });
  if (error || !["disabled", "allowlist", "enabled"].includes(String(data)))
    throw new HttpError(503, "external_effect_guard_unavailable", "Proteção Salvy indisponível.");
  return String(data);
}

async function salvyEffectAllowed(
  service: ReturnType<typeof db>,
  empresaId: string,
): Promise<boolean> {
  const { data, error } = await service.rpc("eva_external_effect_allowed", {
    p_effect: "salvy",
    p_empresa_id: empresaId,
  });
  if (error)
    throw new HttpError(503, "external_effect_guard_unavailable", "Proteção Salvy indisponível.");
  return data === true;
}

async function fetchWithTimeout(
  input: RequestInfo | URL,
  init: RequestInit,
  timeoutMs: number,
): Promise<Response> {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(input, { ...init, signal: controller.signal });
  } catch (error) {
    if (error instanceof DOMException && error.name === "AbortError")
      throw new HttpError(504, "upstream_timeout", "Salvy excedeu o tempo de resposta.");
    throw error;
  } finally {
    clearTimeout(timer);
  }
}

async function salvyRequest(): Promise<unknown> {
  const token = env("SALVY_API_TOKEN");
  const response = await fetchWithTimeout(
    SALVY_BASE_URL,
    {
      method: "GET",
      headers: {
        Authorization: `Bearer ${token}`,
        "Content-Type": "application/json",
      },
    },
    15_000,
  );
  const raw = await response.text();
  let body: unknown = {};
  try {
    body = raw ? JSON.parse(raw) : {};
  } catch {
    body = {};
  }
  if (!response.ok)
    throw new HttpError(
      response.status >= 500 ? 502 : response.status,
      "salvy_request_failed",
      "Falha ao comunicar com a Salvy.",
    );
  return body;
}

Deno.serve(async (request) => {
  try {
    if (request.method !== "POST")
      throw new HttpError(405, "method_not_allowed", "Método não permitido.");
    await requireInternal(request);

    if (request.headers.get("x-eva-salvy-reconcile-enabled") !== "true") {
      return json(200, {
        ok: true,
        checked: 0,
        updated: 0,
        skipped: "salvy_reconcile_disabled",
      });
    }

    const service = db();
    if ((await salvyEffectMode(service)) === "disabled") {
      return json(200, {
        ok: true,
        checked: 0,
        updated: 0,
        skipped: "external_effect_disabled",
      });
    }

    const { data: localNumbers, error: localError } = await service
      .from("salvy_numbers")
      .select("id, empresa_id, provider_number_id, lifecycle_status")
      .not("provider_number_id", "is", null)
      .not("lifecycle_status", "in", "(cancelled)");
    if (localError)
      throw new HttpError(500, "salvy_number_lookup_failed", "Falha ao consultar números Salvy.");

    const allowedEmpresaIds = new Set<string>();
    for (const empresaId of new Set((localNumbers ?? []).map((item) => item.empresa_id))) {
      if (await salvyEffectAllowed(service, empresaId)) allowedEmpresaIds.add(empresaId);
    }
    const scopedNumbers = (localNumbers ?? []).filter((item) =>
      allowedEmpresaIds.has(item.empresa_id),
    );
    if (scopedNumbers.length === 0) {
      return json(200, {
        ok: true,
        checked: 0,
        updated: 0,
        skipped: "external_effect_not_allowlisted",
      });
    }

    const providerPayload = await salvyRequest();
    if (!Array.isArray(providerPayload))
      throw new HttpError(
        502,
        "salvy_invalid_response",
        "A Salvy não retornou a lista de números.",
      );
    const providerNumbers = new Map(
      (providerPayload as SalvyNumber[])
        .filter((item) => typeof item.id === "string" && typeof item.status === "string")
        .map((item) => [item.id!, item]),
    );

    let updated = 0;
    let missingFromProvider = 0;
    for (const local of scopedNumbers) {
      const provider = providerNumbers.get(local.provider_number_id);
      if (!provider) {
        missingFromProvider += 1;
        continue;
      }
      const lifecycleStatus = lifecycleByProviderStatus[String(provider.status).toLowerCase()];
      if (!lifecycleStatus || lifecycleStatus === local.lifecycle_status) continue;
      const values: Record<string, unknown> = {
        lifecycle_status: lifecycleStatus,
        updated_at: new Date().toISOString(),
      };
      if (lifecycleStatus === "active") values.activated_at = new Date().toISOString();
      if (lifecycleStatus === "cancelled") {
        values.cancelled_at = provider.canceledAt ?? new Date().toISOString();
        values.cancel_reason = provider.cancelReason ?? "Cancelado na Salvy.";
      }
      const { error: updateError } = await service
        .from("salvy_numbers")
        .update(values)
        .eq("id", local.id);
      if (updateError)
        throw new HttpError(500, "salvy_number_update_failed", "Falha ao atualizar número Salvy.");
      updated += 1;
    }

    return json(200, {
      ok: true,
      checked: scopedNumbers.length,
      updated,
      missing_from_provider: missingFromProvider,
    });
  } catch (error) {
    const status = error instanceof HttpError ? error.status : 500;
    const code = error instanceof HttpError ? error.code : "internal_error";
    return json(status, {
      error: {
        code,
        message: status < 500 && error instanceof Error ? error.message : "Erro interno.",
      },
    });
  }
});
