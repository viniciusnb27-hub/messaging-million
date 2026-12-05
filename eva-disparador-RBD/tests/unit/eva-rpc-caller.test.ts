import { beforeEach, describe, expect, it, vi } from "vitest";

const rpcMock = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...args: unknown[]) => rpcMock(...args) },
}));

import { createRpcCaller } from "@/lib/eva/rpc";

describe("createRpcCaller", () => {
  beforeEach(() => rpcMock.mockReset());

  it("devolve os dados quando o banco responde sem erro", async () => {
    rpcMock.mockResolvedValue({ data: { ok: true }, error: null });
    const rpc = createRpcCaller("eva_teste_rpc_failed");
    await expect(rpc<{ ok: boolean }>("minha_rpc", { p_id: 1 })).resolves.toEqual({ ok: true });
    expect(rpcMock).toHaveBeenCalledWith("minha_rpc", { p_id: 1 });
  });

  it("usa argumentos vazios quando nenhum é passado", async () => {
    rpcMock.mockResolvedValue({ data: null, error: null });
    await createRpcCaller("x")("minha_rpc");
    expect(rpcMock).toHaveBeenCalledWith("minha_rpc", {});
  });

  it("lança o texto do banco quando há erro", async () => {
    rpcMock.mockResolvedValue({ data: null, error: { message: "Sem permissão." } });
    await expect(createRpcCaller("eva_teste_rpc_failed")("minha_rpc")).rejects.toThrow(
      "Sem permissão.",
    );
  });

  it("lança o código de falha com o nome da RPC quando o erro vem sem texto", async () => {
    rpcMock.mockResolvedValue({ data: null, error: {} });
    await expect(createRpcCaller("eva_teste_rpc_failed")("minha_rpc")).rejects.toThrow(
      "eva_teste_rpc_failed:minha_rpc",
    );
  });
});
