import { beforeEach, describe, expect, it, vi } from "vitest";

const { rpc } = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/rpc", () => ({ evaRpc: rpc }));
vi.mock("@/lib/eva/campaigns/campaign-actions-client", () => ({ looseDb: { rpc } }));

import { salvarPeca } from "@/lib/eva/campaigns/message-library-client";

describe("salvarPeca", () => {
  beforeEach(() => {
    rpc.mockReset();
    rpc.mockResolvedValue({ data: "peca-1", error: null });
  });

  it("envia o prazo do follow-up na chave que a RPC lê", async () => {
    await salvarPeca("empresa-1", null, {
      segmento: "mei_beauty",
      etapa: "followup",
      parte: "saudacao",
      texto: "Oi de novo",
      fatos: [],
      followupAposHoras: 72,
    });

    const [nome, args] = rpc.mock.calls[0];
    expect(nome).toBe("eva_mv_peca_salvar");
    expect(args.p_dados.followup_apos_horas).toBe(72);
    expect(args.p_dados).not.toHaveProperty("followupAposHoras");
    expect(args.p_dados.produto).toBe("mobimedical");
  });

  it("manda nulo fora do follow-up", async () => {
    await salvarPeca("empresa-1", "peca-1", {
      segmento: "mei_beauty",
      etapa: "abertura",
      parte: "saudacao",
      texto: "Oi",
      fatos: [],
    });

    expect(rpc.mock.calls[0][1].p_dados.followup_apos_horas).toBeNull();
  });
});
