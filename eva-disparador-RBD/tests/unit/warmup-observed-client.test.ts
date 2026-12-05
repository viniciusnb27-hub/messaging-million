import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...args: unknown[]) => rpc(...args), functions: { invoke: vi.fn() } },
}));

import {
  loadWarmupObserved,
  loadWarmupThread,
  resolveWarmupReview,
  setWarmupPartner,
} from "@/lib/eva/warmup-client";

beforeEach(() => rpc.mockReset());

describe("aquecimento observado (client)", () => {
  it("chama a visão geral com o parâmetro do contrato", async () => {
    rpc.mockResolvedValue({ data: { enabled: true, chips: [], reviews: [] }, error: null });
    const result = await loadWarmupObserved("e1");
    expect(rpc).toHaveBeenCalledWith("eva_warmup_observed_overview", { p_empresa_id: "e1" });
    expect(result?.enabled).toBe(true);
  });

  it("devolve null quando a RPC ainda não existe", async () => {
    for (const code of ["PGRST202", "42883"]) {
      rpc.mockResolvedValue({ data: null, error: { code, message: "x" } });
      expect(await loadWarmupObserved("e1")).toBeNull();
    }
  });

  it("traduz 42501 e 22023 para português", async () => {
    rpc.mockResolvedValue({ data: null, error: { code: "42501" } });
    await expect(setWarmupPartner("e1", "5511", "partner", "motivo")).rejects.toThrow(
      "Só o dono pode fazer isso.",
    );
    rpc.mockResolvedValue({ data: null, error: { code: "22023" } });
    await expect(resolveWarmupReview("e1", "o1", "customer", "x")).rejects.toThrow(
      "Dados inválidos",
    );
  });

  it("monta os argumentos da conversa, da revisão e do parceiro", async () => {
    rpc.mockResolvedValue({ data: { messages: [], ok: true }, error: null });
    await loadWarmupThread("e1", "d1", "5511");
    expect(rpc).toHaveBeenLastCalledWith("eva_warmup_observed_thread", {
      p_empresa_id: "e1",
      p_device_id: "d1",
      p_partner_phone: "5511",
    });
    await resolveWarmupReview("e1", "o1", "warmup", "é chip nosso");
    expect(rpc).toHaveBeenLastCalledWith("eva_warmup_review_resolve", {
      p_empresa_id: "e1",
      p_observed_id: "o1",
      p_as: "warmup",
      p_reason: "é chip nosso",
    });
    await setWarmupPartner("e1", "5511", "customer", "cliente");
    expect(rpc).toHaveBeenLastCalledWith("eva_warmup_partner_set", {
      p_empresa_id: "e1",
      p_phone: "5511",
      p_kind: "customer",
      p_reason: "cliente",
    });
  });
});
