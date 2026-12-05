import { afterEach, describe, expect, it, vi } from "vitest";
import { fetchWithTimeout } from "@/integrations/supabase/client";

afterEach(() => vi.unstubAllGlobals());

describe("fetchWithTimeout", () => {
  it("não mexe em chamadas fora de REST e login", async () => {
    const spy = vi.fn().mockResolvedValue(new Response("ok"));
    vi.stubGlobal("fetch", spy);
    await fetchWithTimeout("https://x.supabase.co/functions/v1/algo", { method: "POST" });
    expect(spy).toHaveBeenCalledWith("https://x.supabase.co/functions/v1/algo", { method: "POST" });
  });
  it("converte a espera longa em erro em português", async () => {
    vi.stubGlobal(
      "fetch",
      vi.fn(
        (_u: string, init: RequestInit) =>
          new Promise((_res, rej) =>
            init.signal!.addEventListener("abort", () => rej(init.signal!.reason)),
          ),
      ),
    );
    await expect(fetchWithTimeout("https://x.supabase.co/rest/v1/t", {}, 10)).rejects.toThrow(
      "A consulta demorou demais",
    );
  });
});
