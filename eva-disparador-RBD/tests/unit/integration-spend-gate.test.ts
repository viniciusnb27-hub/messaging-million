import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  integrationSpendAllowed,
  resetIntegrationSpendGateCache,
  spendKeyForLlmProvider,
} from "../../supabase/functions/_shared/integration-spend-gate";

const EMPRESA = "f1500000-0000-4000-8000-000000000001";

function client(data: unknown, error: { message?: string } | null = null) {
  return { rpc: vi.fn(async () => ({ data, error })) };
}

describe("gate de limite de gasto", () => {
  beforeEach(() => resetIntegrationSpendGateCache());

  it("desligado: libera sem nenhuma chamada ao banco", async () => {
    const c = client(false);
    expect(await integrationSpendAllowed(c, EMPRESA, "openai", { enabled: false })).toBe(true);
    expect(c.rpc).not.toHaveBeenCalled();
  });

  it("ligado: bloqueia quando o banco diz que está pausada", async () => {
    const c = client(false);
    expect(await integrationSpendAllowed(c, EMPRESA, "openai", { enabled: true })).toBe(false);
    expect(c.rpc).toHaveBeenCalledWith("eva_integration_spend_gate", {
      p_empresa: EMPRESA,
      p_key: "openai",
    });
  });

  it("guarda a resposta por 60 s e consulta de novo depois", async () => {
    const c = client(true);
    await integrationSpendAllowed(c, EMPRESA, "elevenlabs", { enabled: true, now: 1_000 });
    await integrationSpendAllowed(c, EMPRESA, "elevenlabs", { enabled: true, now: 30_000 });
    expect(c.rpc).toHaveBeenCalledTimes(1);
    await integrationSpendAllowed(c, EMPRESA, "elevenlabs", { enabled: true, now: 62_000 });
    expect(c.rpc).toHaveBeenCalledTimes(2);
  });

  it("separa por empresa e por integração", async () => {
    const c = client(true);
    await integrationSpendAllowed(c, EMPRESA, "openai", { enabled: true });
    await integrationSpendAllowed(c, EMPRESA, "deepseek", { enabled: true });
    await integrationSpendAllowed(c, "outra", "openai", { enabled: true });
    expect(c.rpc).toHaveBeenCalledTimes(3);
  });

  it("erro do banco ou exceção libera e não guarda", async () => {
    const failing = client(null, { message: "boom" });
    expect(await integrationSpendAllowed(failing, EMPRESA, "openai", { enabled: true })).toBe(true);
    const throwing = {
      rpc: vi.fn(async () => {
        throw new Error("rede");
      }),
    };
    expect(await integrationSpendAllowed(throwing, EMPRESA, "openai", { enabled: true })).toBe(
      true,
    );
  });

  it("sem empresa libera", async () => {
    const c = client(false);
    expect(await integrationSpendAllowed(c, null, "openai", { enabled: true })).toBe(true);
    expect(c.rpc).not.toHaveBeenCalled();
  });

  it("mapeia o provedor do agente para a chave de limite", () => {
    expect(spendKeyForLlmProvider("deepseek")).toBe("deepseek");
    expect(spendKeyForLlmProvider("claude")).toBe("anthropic");
    expect(spendKeyForLlmProvider("gemini")).toBe("gemini");
    expect(spendKeyForLlmProvider("openai")).toBe("openai");
    expect(spendKeyForLlmProvider(null)).toBe("openai");
  });
});
