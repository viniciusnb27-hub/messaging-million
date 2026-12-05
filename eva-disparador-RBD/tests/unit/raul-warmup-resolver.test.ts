import { describe, expect, it, vi } from "vitest";
import {
  resolveWarmupForRaul,
  RaulWarmupResolutionError,
} from "../../supabase/functions/_shared/raulWarmupResolver";

const warmupId = "11111111-1111-4111-8111-111111111111";
const empresaId = "22222222-2222-4222-8222-222222222222";

function serviceFixture(input: {
  warmup?: Record<string, unknown> | null;
  warmupError?: boolean;
  credential?: Record<string, unknown> | null;
  credentialError?: boolean;
}) {
  const rpc = vi.fn(() => ({
    maybeSingle: async () => ({
      data: input.credential ?? null,
      error: input.credentialError ? { message: "db error" } : null,
    }),
  }));

  return {
    rpc,
    from: vi.fn(() => ({
      select: () => ({
        eq: () => ({
          maybeSingle: async () => ({
            data: input.warmup ?? null,
            error: input.warmupError ? { message: "db error" } : null,
          }),
        }),
      }),
    })),
  };
}

describe("Raul warmup resolver", () => {
  it("resolves a tenant-bound UAZAPI warmup and token only server-side", async () => {
    const service = serviceFixture({
      warmup: {
        id: warmupId,
        empresa_id: empresaId,
        provider: "uazapi",
        instance_name: "mobi-1",
      },
      credential: { token: "private-token" },
    });

    await expect(
      resolveWarmupForRaul(service as never, { warmupId, empresaId, requireToken: true }),
    ).resolves.toEqual({
      id: warmupId,
      empresaId,
      provider: "uazapi",
      instanceName: "mobi-1",
      token: "private-token",
    });
    expect(service.rpc).toHaveBeenCalledWith("get_chip_warmup_credentials_for_service", {
      p_warmup_id: warmupId,
    });
  });

  it("does not reveal a warmup belonging to another company", async () => {
    const service = serviceFixture({
      warmup: {
        id: warmupId,
        empresa_id: "33333333-3333-4333-8333-333333333333",
        provider: "evolution",
        instance_name: "other-tenant",
      },
    });

    await expect(
      resolveWarmupForRaul(service as never, { warmupId, empresaId, requireToken: false }),
    ).rejects.toMatchObject<Partial<RaulWarmupResolutionError>>({
      code: "raul_warmup_not_found",
      status: 404,
    });
    expect(service.rpc).not.toHaveBeenCalled();
  });

  it("blocks WAHA even though Raul documents it because EVA runtime authority is absent", async () => {
    const service = serviceFixture({
      warmup: {
        id: warmupId,
        empresa_id: empresaId,
        provider: "waha",
        instance_name: "waha-1",
      },
    });

    await expect(
      resolveWarmupForRaul(service as never, { warmupId, empresaId, requireToken: false }),
    ).rejects.toMatchObject<Partial<RaulWarmupResolutionError>>({
      code: "raul_provider_not_supported",
      status: 409,
    });
  });

  it("fails closed when provision requires a missing private token", async () => {
    const service = serviceFixture({
      warmup: {
        id: warmupId,
        empresa_id: empresaId,
        provider: "evolution",
        instance_name: "evo-1",
      },
      credential: null,
    });

    await expect(
      resolveWarmupForRaul(service as never, { warmupId, empresaId, requireToken: true }),
    ).rejects.toMatchObject<Partial<RaulWarmupResolutionError>>({
      code: "raul_token_missing",
      status: 409,
    });
  });

  it("does not read the token for the destructive remove payload", async () => {
    const service = serviceFixture({
      warmup: {
        id: warmupId,
        empresa_id: empresaId,
        provider: "evolution",
        instance_name: "evo-1",
      },
    });

    const resolved = await resolveWarmupForRaul(service as never, {
      warmupId,
      empresaId,
      requireToken: false,
    });

    expect(resolved.token).toBeNull();
    expect(service.rpc).not.toHaveBeenCalled();
  });

  it("fails closed on a service lookup error", async () => {
    const service = serviceFixture({ warmupError: true });

    await expect(
      resolveWarmupForRaul(service as never, { warmupId, empresaId, requireToken: false }),
    ).rejects.toMatchObject<Partial<RaulWarmupResolutionError>>({
      code: "raul_warmup_lookup_failed",
      status: 503,
    });
  });
});
