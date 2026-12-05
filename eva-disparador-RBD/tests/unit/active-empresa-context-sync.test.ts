// @vitest-environment jsdom
import { beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...args: unknown[]) => rpc(...args) },
}));

import { syncActiveEmpresaContext } from "@/hooks/useActiveEmpresaContextSync";

describe("active company kept on the server (login único)", () => {
  beforeEach(() => {
    rpc.mockReset();
    window.sessionStorage.clear();
  });

  it("sends the company once per tab", async () => {
    rpc.mockResolvedValue({ data: {}, error: null });
    expect(await syncActiveEmpresaContext("user-1", "empresa-a")).toBe(true);
    expect(await syncActiveEmpresaContext("user-1", "empresa-a")).toBe(false);
    expect(rpc).toHaveBeenCalledTimes(1);
    expect(rpc).toHaveBeenCalledWith("eva_set_active_context", {
      p_empresa_id: "empresa-a",
      p_product_tenant_id: null,
      p_source: "eva",
    });
  });

  it("sends again when the company changes", async () => {
    rpc.mockResolvedValue({ data: {}, error: null });
    await syncActiveEmpresaContext("user-1", "empresa-a");
    await syncActiveEmpresaContext("user-1", "empresa-b");
    expect(rpc).toHaveBeenCalledTimes(2);
  });

  it("never breaks the EVA when the RPC is missing or denied", async () => {
    rpc.mockResolvedValueOnce({ data: null, error: { code: "PGRST202" } });
    expect(await syncActiveEmpresaContext("user-1", "empresa-a")).toBe(false);
    rpc.mockRejectedValueOnce(new Error("network"));
    expect(await syncActiveEmpresaContext("user-1", "empresa-b")).toBe(false);
  });
});
