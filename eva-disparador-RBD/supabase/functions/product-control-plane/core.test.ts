import {
  CARDAPIO_PRODUCT_CODE,
  ProductControlPlaneError,
  executeProductControlRequest,
  isAllowedCardapioRedirect,
  isProductControlPlaneEnabled,
} from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

async function assertRejects(
  operation: () => Promise<unknown>,
  expectedCode: string,
): Promise<void> {
  try {
    await operation();
  } catch (error) {
    if (error instanceof ProductControlPlaneError && error.code === expectedCode) return;
    throw error;
  }
  throw new Error("operation unexpectedly resolved");
}

const request = {
  action: "sso.issue" as const,
  productCode: CARDAPIO_PRODUCT_CODE,
  tenantId: "11111111-1111-4111-8111-111111111111",
  subjectId: "22222222-2222-4222-8222-222222222222",
  redirectUri: "https://staging.cardapio.yattatecnologia.com/auth/sso",
  correlationId: "33333333-3333-4333-8333-333333333333",
};

Deno.test("Cardápio remains disabled unless both staging switches are explicit", () => {
  assertEquals(isProductControlPlaneEnabled(undefined, undefined), false);
  assertEquals(isProductControlPlaneEnabled("staging", "false"), false);
  assertEquals(isProductControlPlaneEnabled("real", "true"), false);
  assertEquals(isProductControlPlaneEnabled("staging", "true"), true);
});

Deno.test("allows only the reviewed Cardápio redirect origins", () => {
  assertEquals(isAllowedCardapioRedirect("https://cardapio.yattatecnologia.com/auth/sso"), true);
  assertEquals(
    isAllowedCardapioRedirect("https://staging.cardapio.yattatecnologia.com/auth/sso"),
    true,
  );
  assertEquals(isAllowedCardapioRedirect("https://attacker.example/auth/sso"), false);
  assertEquals(
    isAllowedCardapioRedirect("https://cardapio.yattatecnologia.com.evil.example/auth/sso"),
    false,
  );
  assertEquals(
    isAllowedCardapioRedirect("https://cardapio.yattatecnologia.com:8443/auth/sso"),
    false,
  );
});

Deno.test("uses the product-scoped handoff RPC with no external transport", async () => {
  const calls: Array<{ name: string; args: Record<string, string> }> = [];
  const result = await executeProductControlRequest(
    {
      rpc: async (name, args) => {
        calls.push({ name, args });
        return { data: { handoffId: "handoff-1", token: "opaque" }, error: null };
      },
    },
    request,
  );

  assertEquals(result.handoffId, "handoff-1");
  assertEquals(calls.length, 1);
  assertEquals(calls[0].name, "eva_product_control_handoff_issue");
  assertEquals(calls[0].args.p_product_code, "CARDAPIO_DIGITAL");
  assertEquals(calls[0].args.p_tenant_id, request.tenantId);
  assertEquals(calls[0].args.p_subject_id, request.subjectId);
  assertEquals(calls[0].args.p_redirect_uri, request.redirectUri);
});

Deno.test("denies a disabled product response", async () => {
  await assertRejects(
    () =>
      executeProductControlRequest(
        {
          rpc: async () => ({ data: { entitled: false }, error: null }),
        },
        request,
      ),
    "product_access_denied",
  );
});

Deno.test("uses only the four stable public broker RPC signatures", async () => {
  const calls: Array<{ name: string; args: Record<string, string> }> = [];
  const service = {
    rpc: async (name: string, args: Record<string, string>) => {
      calls.push({ name, args });
      if (name === "eva_product_control_entitlement_get") {
        return { data: { entitled: true }, error: null };
      }
      if (name === "eva_product_control_provision") {
        return { data: { provisioned: true }, error: null };
      }
      return { data: { empresaId: request.tenantId, userId: request.subjectId }, error: null };
    },
  };

  await executeProductControlRequest(service, {
    action: "entitlement.get",
    productCode: CARDAPIO_PRODUCT_CODE,
    tenantId: request.tenantId,
    correlationId: request.correlationId,
  });
  await executeProductControlRequest(service, {
    action: "provision",
    productCode: CARDAPIO_PRODUCT_CODE,
    tenantId: request.tenantId,
    idempotencyKey: "mobipedidos-provision-0001",
    correlationId: request.correlationId,
  });
  await executeProductControlRequest(service, {
    action: "sso.consume",
    productCode: CARDAPIO_PRODUCT_CODE,
    handoffToken: "A".repeat(43),
    correlationId: request.correlationId,
  });

  assertEquals(calls, [
    {
      name: "eva_product_control_entitlement_get",
      args: {
        p_product_code: "CARDAPIO_DIGITAL",
        p_tenant_id: request.tenantId,
      },
    },
    {
      name: "eva_product_control_provision",
      args: {
        p_product_code: "CARDAPIO_DIGITAL",
        p_tenant_id: request.tenantId,
        p_idempotency_key: "mobipedidos-provision-0001",
      },
    },
    {
      name: "eva_product_control_handoff_consume",
      args: {
        p_product_code: "CARDAPIO_DIGITAL",
        p_token: "A".repeat(43),
      },
    },
  ]);
});

Deno.test("fails closed when the canonical RPC is unavailable", async () => {
  await assertRejects(
    () =>
      executeProductControlRequest(
        {
          rpc: async () => ({ data: null, error: { message: "missing" } }),
        },
        request,
      ),
    "product_control_unavailable",
  );
});
