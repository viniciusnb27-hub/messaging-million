export type RaulResolvedWarmup = {
  id: string;
  empresaId: string;
  provider: "evolution" | "uazapi";
  instanceName: string;
  token: string | null;
};

type ServiceClient = {
  // The generated Supabase schema varies between isolated Edge deployments.
  // Keep the boundary structural so a real service client and the focused test
  // double remain compatible without recursively instantiating its query types.
  from: (table: string) => any;
  rpc: (fn: string, args: Record<string, unknown>) => any;
};

export class RaulWarmupResolutionError extends Error {
  constructor(
    public readonly code: string,
    public readonly status: number,
    message: string,
  ) {
    super(message);
    this.name = "RaulWarmupResolutionError";
  }
}

function requiredUuidLike(value: string, field: string): string {
  const normalized = String(value ?? "").trim();
  if (
    !/^[0-9a-f]{8}-[0-9a-f]{4}-[1-5][0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(normalized)
  ) {
    throw new RaulWarmupResolutionError("raul_invalid_context", 400, `${field} inválido.`);
  }
  return normalized;
}

function supportedProvider(value: unknown): "evolution" | "uazapi" {
  const normalized = typeof value === "string" ? value.trim().toLowerCase() : "";
  if (normalized !== "evolution" && normalized !== "uazapi") {
    throw new RaulWarmupResolutionError(
      "raul_provider_not_supported",
      409,
      "Provider do chip ainda não possui execução governada.",
    );
  }
  return normalized;
}

export async function resolveWarmupForRaul(
  service: ServiceClient,
  input: {
    warmupId: string;
    empresaId: string;
    requireToken: boolean;
  },
): Promise<RaulResolvedWarmup> {
  const warmupId = requiredUuidLike(input.warmupId, "warmupId");
  const empresaId = requiredUuidLike(input.empresaId, "empresaId");

  const { data, error } = await service
    .from("chip_warmups")
    .select("id, empresa_id, provider, instance_name")
    .eq("id", warmupId)
    .maybeSingle();

  if (error) {
    throw new RaulWarmupResolutionError(
      "raul_warmup_lookup_failed",
      503,
      "Não foi possível validar o chip.",
    );
  }
  if (!data) {
    throw new RaulWarmupResolutionError("raul_warmup_not_found", 404, "Chip não encontrado.");
  }
  if (data.empresa_id !== empresaId) {
    // Do not reveal whether a warmup exists in another tenant.
    throw new RaulWarmupResolutionError("raul_warmup_not_found", 404, "Chip não encontrado.");
  }

  const provider = supportedProvider(data.provider);
  const instanceName = typeof data.instance_name === "string" ? data.instance_name.trim() : "";
  if (!instanceName) {
    throw new RaulWarmupResolutionError(
      "raul_instance_name_missing",
      409,
      "O chip não possui instância válida.",
    );
  }

  let token: string | null = null;
  if (input.requireToken) {
    const credentialResult = await service
      .rpc("get_chip_warmup_credentials_for_service", { p_warmup_id: warmupId })
      .maybeSingle();

    if (credentialResult.error) {
      throw new RaulWarmupResolutionError(
        "raul_credential_lookup_failed",
        503,
        "Não foi possível validar a credencial do chip.",
      );
    }
    token =
      typeof credentialResult.data?.token === "string" ? credentialResult.data.token.trim() : null;
    if (!token) {
      throw new RaulWarmupResolutionError(
        "raul_token_missing",
        409,
        "Credencial do chip não configurada.",
      );
    }
  }

  return {
    id: warmupId,
    empresaId,
    provider,
    instanceName,
    token,
  };
}
