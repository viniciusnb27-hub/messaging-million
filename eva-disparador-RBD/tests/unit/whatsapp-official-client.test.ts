import { describe, expect, it } from "vitest";
import { normalizeOverview } from "@/lib/eva/whatsapp-official-client";

describe("visão geral do WhatsApp oficial", () => {
  it("resposta vazia vira estado vazio, sem quebrar a tela do plano de chips", () => {
    for (const data of [null, undefined, {}]) {
      const overview = normalizeOverview(data);
      expect(overview.enabled).toBe(false);
      expect(overview.ownerCanManage).toBe(false);
      expect(overview.numbers).toEqual([]);
      expect(overview.templates).toEqual([]);
      expect(overview.costs).toMatchObject({
        currency: "BRL",
        estimatedTotal: 0,
        billableMessages: 0,
        conversations: 0,
        byCategory: { marketing: 0, utility: 0, authentication: 0, service: 0 },
      });
      expect(overview.prices).toEqual({});
    }
  });

  it("mantém os valores que vieram e completa só o que faltou", () => {
    const overview = normalizeOverview({
      enabled: true,
      numbers: [{ id: "n1" }],
      costs: { currency: "USD", estimatedTotal: 12.5, byCategory: { marketing: 3 } },
    });
    expect(overview.enabled).toBe(true);
    expect(overview.numbers).toHaveLength(1);
    expect(overview.costs.estimatedTotal).toBe(12.5);
    expect(overview.costs.currency).toBe("USD");
    expect(overview.costs.byCategory).toEqual({
      marketing: 3,
      utility: 0,
      authentication: 0,
      service: 0,
    });
  });
});
