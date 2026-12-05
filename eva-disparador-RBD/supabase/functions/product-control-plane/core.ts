export const CARDAPIO_PRODUCT_CODE = "CARDAPIO_DIGITAL" as const;

const CARDAPIO_REDIRECT_ORIGINS = new Set([
  "https://cardapio.yattatecnologia.com",
  "https://staging.cardapio.yattatecnologia.com",
]);

export function isAllowedCardapioRedirect(value: string): boolean {
  try {
    const url = new URL(value);
    return (
      CARDAPIO_REDIRECT_ORIGINS.has(url.origin) &&
      !url.username &&
      !url.password &&
      !url.port &&
      !url.hash
    );
  } catch {
    return false;
  }
}

export type ProductControlPlaneRequest =
  | {
      action: "entitlement.get";
      productCode: typeof CARDAPIO_PRODUCT_CODE;
      tenantId: string;
      correlationId: string;
    }
  | {
      action: "provision";
      productCode: typeof CARDAPIO_PRODUCT_CODE;
      tenantId: string;
      idempotencyKey: string;
      correlationId: string;
    }
  | {
      action: "sso.issue";
      productCode: typeof CARDAPIO_PRODUCT_CODE;
      tenantId: string;
      subjectId: string;
      redirectUri: string;
      correlationId: string;
    }
  | {
      action: "sso.consume";
      productCode: typeof CARDAPIO_PRODUCT_CODE;
      handoffToken: string;
      correlationId: string;
    };

export type ProductControlPlaneService = {
  rpc: (
    name: string,
    args: Record<string, string>,
  ) => PromiseLike<{ data: unknown; error: unknown | null }>;
};

export class ProductControlPlaneError extends Error {
  constructor(
    public readonly status: number,
    public readonly code: string,
    message: string,
  ) {
    super(message);
  }
}

const RPC_BY_ACTION = {
  "entitlement.get": "eva_product_control_entitlement_get",
  provision: "eva_product_control_provision",
  "sso.issue": "eva_product_control_handoff_issue",
  "sso.consume": "eva_product_control_handoff_consume",
} as const;

function rpcArguments(request: ProductControlPlaneRequest): Record<string, string> {
  switch (request.action) {
    case "entitlement.get":
      return { p_product_code: request.productCode, p_tenant_id: request.tenantId };
    case "provision":
      return {
        p_product_code: request.productCode,
        p_tenant_id: request.tenantId,
        p_idempotency_key: request.idempotencyKey,
      };
    case "sso.issue":
      return {
        p_product_code: request.productCode,
        p_tenant_id: request.tenantId,
        p_subject_id: request.subjectId,
        p_redirect_uri: request.redirectUri,
      };
    case "sso.consume":
      return { p_product_code: request.productCode, p_token: request.handoffToken };
  }
}

function isSafeRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

export function isProductControlPlaneEnabled(
  mode: string | undefined,
  productEnabled: string | undefined,
): boolean {
  return mode === "staging" && productEnabled === "true";
}

export async function executeProductControlRequest(
  service: ProductControlPlaneService,
  request: ProductControlPlaneRequest,
): Promise<Record<string, unknown>> {
  const { data, error } = await service.rpc(RPC_BY_ACTION[request.action], rpcArguments(request));
  if (error || !isSafeRecord(data)) {
    throw new ProductControlPlaneError(
      503,
      "product_control_unavailable",
      "Controle de produto indisponível.",
    );
  }

  const permitted =
    request.action === "entitlement.get"
      ? data.entitled === true
      : request.action === "provision"
        ? data.provisioned === true
        : request.action === "sso.issue"
          ? typeof data.handoffId === "string" && typeof data.token === "string"
          : typeof data.empresaId === "string" && typeof data.userId === "string";

  if (!permitted) {
    throw new ProductControlPlaneError(
      403,
      "product_access_denied",
      "Produto não está liberado para esta operação.",
    );
  }

  return data;
}
