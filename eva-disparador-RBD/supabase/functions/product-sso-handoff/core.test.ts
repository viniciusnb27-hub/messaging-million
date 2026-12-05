import {
  CARDAPIO_SSO_TARGET,
  ProductSsoHandoffError,
  issueProductSsoHandoff,
  isProductSsoHandoffEnabled,
} from "./core.ts";

function assertEquals<T>(actual: T, expected: T): void {
  if (JSON.stringify(actual) !== JSON.stringify(expected)) {
    throw new Error(`expected ${JSON.stringify(expected)}, received ${JSON.stringify(actual)}`);
  }
}

async function assertRejects(action: () => Promise<unknown>, code: string): Promise<void> {
  try {
    await action();
  } catch (error) {
    if (error instanceof ProductSsoHandoffError && error.code === code) return;
    throw error;
  }
  throw new Error("operation unexpectedly resolved");
}

Deno.test("CARDAPIO_DIGITAL browser handoff is disabled by default", () => {
  assertEquals(isProductSsoHandoffEnabled(undefined, undefined), false);
  assertEquals(isProductSsoHandoffEnabled("staging", "false"), false);
  assertEquals(isProductSsoHandoffEnabled("real", "true"), false);
  assertEquals(isProductSsoHandoffEnabled("staging", "true"), true);
});

Deno.test("issues only the fixed Cardápio target with a broker token", async () => {
  const calls: Array<{ name: string; args: Record<string, string> }> = [];
  const result = await issueProductSsoHandoff(
    {
      rpc: async (name, args) => {
        calls.push({ name, args });
        return {
          data: { token: "a".repeat(64), expiresAt: "2026-08-30T12:00:00.000Z" },
          error: null,
        };
      },
    },
    {
      empresaId: "11111111-1111-4111-8111-111111111111",
      userId: "22222222-2222-4222-8222-222222222222",
    },
  );

  assertEquals(calls, [
    {
      name: "eva_product_control_handoff_issue",
      args: {
        p_product_code: "CARDAPIO_DIGITAL",
        p_tenant_id: "11111111-1111-4111-8111-111111111111",
        p_subject_id: "22222222-2222-4222-8222-222222222222",
        p_redirect_uri: CARDAPIO_SSO_TARGET,
        p_ttl_seconds: "60",
      },
    },
  ]);
  assertEquals(result, {
    targetUrl: `${CARDAPIO_SSO_TARGET}?handoff=${"a".repeat(64)}`,
    expiresAt: "2026-08-30T12:00:00.000Z",
  });
});

Deno.test("fails closed when the broker omits a valid opaque token", async () => {
  await assertRejects(
    () =>
      issueProductSsoHandoff(
        {
          rpc: async () => ({
            data: { token: "unsafe", expiresAt: "2026-08-30T12:00:00.000Z" },
            error: null,
          }),
        },
        {
          empresaId: "11111111-1111-4111-8111-111111111111",
          userId: "22222222-2222-4222-8222-222222222222",
        },
      ),
    "product_sso_unavailable",
  );
});
