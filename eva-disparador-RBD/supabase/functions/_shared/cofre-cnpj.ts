import { createServiceClient, fetchWithTimeout, HttpError } from "./request-security.ts";

type ServiceClient = ReturnType<typeof createServiceClient>;

export async function serverConfig(db: ServiceClient, name: string): Promise<string> {
  const fromEnvironment = Deno.env.get(name)?.trim();
  if (fromEnvironment) return fromEnvironment;
  const { data, error } = await db.rpc("get_crm_erp_server_config", { requested_key: name });
  if (error) throw error;
  return typeof data === "string" ? data.trim() : "";
}

function cleanUpstreamError(response: Response): string {
  if (response.status === 401 || response.status === 403)
    return "Integração do Cofre sem autorização.";
  if (response.status === 404) return "CNPJ não encontrado no Cofre.";
  return "Cofre indisponível para consulta agora.";
}

/** Shared YATTA_COFRE_CNPJ adapter used by the EVA and Super Gestor gateways. */
export async function lookupCofreCompany(db: ServiceClient, cnpj: string): Promise<unknown | null> {
  const baseUrl = (await serverConfig(db, "COFRE_CRM_API_BASE_URL")).replace(/\/$/, "");
  const apiToken = await serverConfig(db, "COFRE_CRM_API_TOKEN");
  if (!baseUrl || !apiToken) {
    throw new HttpError(
      503,
      "cofre_not_configured",
      "Integração do Cofre ainda não está configurada.",
    );
  }

  const response = await fetchWithTimeout(
    `${baseUrl}/api/v1/cnpj/${cnpj}?fields=basic,address,tax,simples,ifood&availableFields=false`,
    {
      headers: {
        authorization: `Bearer ${apiToken}`,
        accept: "application/json",
      },
    },
    12_000,
  );
  if (response.status === 404) return null;
  if (!response.ok) {
    throw new HttpError(502, "cofre_lookup_failed", cleanUpstreamError(response));
  }

  const payload = await response.json().catch(() => null);
  if (!payload || typeof payload !== "object") {
    throw new HttpError(502, "cofre_schema_drift", "Resposta inválida do Cofre.");
  }
  return payload;
}
