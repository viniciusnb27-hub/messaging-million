import { describe, expect, it, vi } from "vitest";
import { syncOfferedOnSend } from "@/lib/eva/lead-vault/campaign-audience";

const CAMPAIGN = "e8280300-0000-4000-8000-000000000101";
const EMPRESA = "e8280300-0000-4000-8000-000000000010";
const env = {
  LEAD_DATA_SOURCE_MODE: "NODE_PRIMARY",
  LEAD_DATA_NODE_READ_ONLY_ENABLED: "true",
  LEAD_DATA_NODE_PRIVATE_URL: "http://lead-data.internal:8088",
  LEAD_DATA_NODE_ALLOWED_HOSTS: "lead-data.internal",
  LEAD_DATA_S2S_KEY_ID: "key-1",
  LEAD_DATA_S2S_SECRET: "x".repeat(40),
  SUPABASE_URL: "https://example.supabase.co",
  SUPABASE_PUBLISHABLE_KEY: "pk",
  LEAD_DATA_CAMPAIGN_AUDIENCE_ENABLED: "true",
} as unknown as NodeJS.ProcessEnv;
const request = () =>
  new Request("https://eva.test/api/lead-data/v1/campaign-audience", {
    method: "POST",
    headers: { authorization: "Bearer token" },
  });

function rpcFetch(phones: string[]) {
  const calls: string[] = [];
  const fetchImpl = vi.fn(async (url: string) => {
    const fn = String(url).split("/rpc/")[1];
    calls.push(fn);
    const body =
      fn === "eva_campaign_offered_take" ? { empresaId: EMPRESA, phones } : phones.length;
    return new Response(JSON.stringify(body), { status: 200 });
  });
  return { calls, fetchImpl: fetchImpl as unknown as typeof fetch };
}

describe("ofertado marcado no envio (flag eva.campanhas_lotes_sequencia)", () => {
  it("marca no Cofre só os telefones já enviados e confirma no banco", async () => {
    const { calls, fetchImpl } = rpcFetch(["5541988000001", "5541988000002"]);
    const markOffered = vi.fn().mockResolvedValue({ marked: 2 });
    const result = await syncOfferedOnSend(request(), CAMPAIGN, { env, fetchImpl, markOffered });
    expect(result).toEqual({ marked: 2 });
    expect(markOffered).toHaveBeenCalledWith(
      expect.objectContaining({ empresaId: EMPRESA, phones: ["5541988000001", "5541988000002"] }),
    );
    expect(calls).toEqual(["eva_campaign_offered_take", "eva_campaign_offered_ack"]);
  });

  it("com a flag desligada o banco devolve lista vazia e nada é marcado", async () => {
    const { calls, fetchImpl } = rpcFetch([]);
    const markOffered = vi.fn();
    const result = await syncOfferedOnSend(request(), CAMPAIGN, { env, fetchImpl, markOffered });
    expect(result).toEqual({ marked: 0 });
    expect(markOffered).not.toHaveBeenCalled();
    expect(calls).toEqual(["eva_campaign_offered_take"]);
  });

  it("falha do Cofre não confirma no banco: o contato volta na próxima rodada", async () => {
    const { calls, fetchImpl } = rpcFetch(["5541988000001"]);
    const markOffered = vi.fn().mockRejectedValue(new Error("cofre"));
    await expect(
      syncOfferedOnSend(request(), CAMPAIGN, { env, fetchImpl, markOffered }),
    ).rejects.toThrow();
    expect(calls).not.toContain("eva_campaign_offered_ack");
  });
});
