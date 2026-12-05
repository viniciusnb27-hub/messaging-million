import { describe, expect, it } from "vitest";
// @ts-expect-error módulo .mjs sem tipos
import { cancelOpenEmergency } from "../../scripts/lib/video-consult-probe-decision.mjs";

const fakePage = ({ present = true, failConfirm = false } = {}) => {
  const clicks: string[] = [];
  const btn = (name: RegExp) => ({
    first: () => ({
      count: async () => (present ? 1 : 0),
      click: async () => {
        if (failConfirm && name.source.includes("sim")) throw new Error("falhou");
        clicks.push(name.source);
      },
    }),
  });
  return { clicks, getByRole: (_role: string, { name }: { name: RegExp }) => btn(name) };
};

describe("cancelamento do pronto atendimento do probe", () => {
  it("abre e confirma o cancelamento", async () => {
    const page = fakePage();
    expect(await cancelOpenEmergency(page)).toBe("cancelado");
    expect(page.clicks).toHaveLength(2);
  });
  it("sem botão na tela não faz nada (idempotente)", async () => {
    const page = fakePage({ present: false });
    expect(await cancelOpenEmergency(page)).toBe("nada_a_cancelar");
    expect(page.clicks).toHaveLength(0);
  });
  it("erro não lança", async () => {
    expect(await cancelOpenEmergency(fakePage({ failConfirm: true }))).toBe("falhou");
  });
});
