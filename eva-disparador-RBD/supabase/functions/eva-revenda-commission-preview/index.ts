import {
  buildSellerPeriodCommission,
  type SellerCommissionContractInput,
} from "../_shared/mobimedical-reseller-policy.ts";
import {
  createUserClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const inputSchema = z
  .object({
    empresa_id: z.string().uuid(),
    business_unit_id: z.string().uuid().nullable().optional(),
    period_month: z
      .string()
      .regex(/^\d{4}-(0[1-9]|1[0-2])-01$/)
      .optional(),
  })
  .strict();

type CommissionSource = {
  id: string;
  sellerUserId: string;
  firstPaymentAt: string;
  contractAmountCents: number;
  billingMode: "monthly" | "annual_upfront";
};

type CommissionSourcesResult = {
  businessUnitId: string | null;
  periodMonth: string;
  contracts: CommissionSource[];
};

function isRecord(value: unknown): value is Record<string, unknown> {
  return value !== null && typeof value === "object" && !Array.isArray(value);
}

function assertSourceResult(value: unknown): CommissionSourcesResult {
  if (
    !isRecord(value) ||
    !(value.businessUnitId === null || typeof value.businessUnitId === "string") ||
    typeof value.periodMonth !== "string" ||
    !/^\d{4}-(0[1-9]|1[0-2])-01$/.test(value.periodMonth) ||
    !Array.isArray(value.contracts)
  ) {
    throw new HttpError(502, "commission_sources_invalid", "Fontes de comissão indisponíveis.");
  }

  const contracts = value.contracts.map((row): CommissionSource => {
    if (
      !isRecord(row) ||
      typeof row.id !== "string" ||
      typeof row.sellerUserId !== "string" ||
      typeof row.firstPaymentAt !== "string" ||
      !Number.isSafeInteger(row.contractAmountCents) ||
      (row.billingMode !== "monthly" && row.billingMode !== "annual_upfront")
    ) {
      throw new HttpError(502, "commission_sources_invalid", "Fontes de comissão indisponíveis.");
    }
    return {
      id: row.id,
      sellerUserId: row.sellerUserId,
      firstPaymentAt: row.firstPaymentAt,
      contractAmountCents: row.contractAmountCents as number,
      billingMode: row.billingMode,
    };
  });

  return {
    businessUnitId: value.businessUnitId,
    periodMonth: value.periodMonth,
    contracts,
  };
}

export async function handleCommissionPreview(request: Request): Promise<Response> {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    await requireUser(request);
    const input = await readValidatedJson(request, inputSchema);
    const userClient = createUserClient(request);
    const { data, error } = await userClient.rpc("eva_revenda_commission_sources", {
      p_empresa_id: input.empresa_id,
      p_business_unit_id: input.business_unit_id ?? null,
      p_period_month: input.period_month ?? null,
    });
    if (error) {
      const denied = isRecord(error) && error.code === "42501";
      throw new HttpError(
        denied ? 403 : 503,
        denied ? "commission_sources_forbidden" : "commission_sources_unavailable",
        denied
          ? "Não foi possível consultar as fontes autorizadas para esta prévia."
          : "As fontes para esta prévia estão temporariamente indisponíveis.",
      );
    }

    const sources = assertSourceResult(data);
    const contractsBySeller = new Map<string, SellerCommissionContractInput[]>();
    for (const contract of sources.contracts) {
      const sellerContracts = contractsBySeller.get(contract.sellerUserId) ?? [];
      sellerContracts.push({
        id: contract.id,
        firstPaymentAt: contract.firstPaymentAt,
        contractAmountCents: contract.contractAmountCents,
        billingMode: contract.billingMode,
      });
      contractsBySeller.set(contract.sellerUserId, sellerContracts);
    }

    const sellers = [...contractsBySeller.entries()]
      .sort(([left], [right]) => (left < right ? -1 : left > right ? 1 : 0))
      .map(([sellerUserId, contracts]) => ({
        sellerUserId,
        ...buildSellerPeriodCommission(contracts),
      }));

    return jsonResponse(request, 200, {
      businessUnitId: sources.businessUnitId,
      periodMonth: sources.periodMonth,
      sellers,
      mode: "preview",
      externalEffects: false,
    });
  } catch (error) {
    return errorResponse(request, error);
  }
}

if (import.meta.main) {
  Deno.serve(handleCommissionPreview);
}
