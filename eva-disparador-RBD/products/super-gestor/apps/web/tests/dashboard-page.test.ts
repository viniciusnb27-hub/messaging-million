import { describe, expect, it } from "vitest";
import type { PlatformModule } from "@yatta/tenant-config";
import {
  countActiveSellers,
  pluralize,
  resolveDashboardKind,
  visibleAssetMetrics,
} from "../src/pages/DashboardPage";

describe("DashboardPage operational metrics", () => {
  it("counts active sellers without including supervisors or suspended accounts", () => {
    expect(
      countActiveSellers([
        {
          id: "1",
          name: "Vendedor 1",
          role: "Vendedor",
          team: "A",
          referral: "A1",
          sales: 2,
          status: "ATIVO",
        },
        {
          id: "2",
          name: "Supervisora",
          role: "Supervisora",
          team: "A",
          referral: "S1",
          sales: 0,
          status: "ATIVO",
        },
        {
          id: "3",
          name: "Vendedor 2",
          role: "Vendedor",
          team: "A",
          referral: "A2",
          sales: 4,
          status: "INATIVO",
        },
      ]),
    ).toBe(1);
  });
});

describe("DashboardPage profile selection", () => {
  const modules =
    (...enabled: PlatformModule[]) =>
    (module: PlatformModule) =>
      enabled.includes(module);

  it("shows the vehicle dashboard when vehicle sales or rentals are enabled", () => {
    expect(
      resolveDashboardKind("YATTA_PATRIMONIO_RECEBIVEIS", modules("assets", "vehicle_sales")),
    ).toBe("vehicles");
    expect(resolveDashboardKind("EVA_FLOW", modules("vehicle_rentals"))).toBe("vehicles");
  });

  it("keeps the other profiles unchanged", () => {
    expect(resolveDashboardKind("EVA_FLOW", modules("property_leases"))).toBe("flow");
    expect(resolveDashboardKind("YATTA_PATRIMONIO_RECEBIVEIS", modules("assets"))).toBe("assets");
    expect(resolveDashboardKind("OUTRO", modules("assets", "property_leases"))).toBe("assets");
    expect(resolveDashboardKind("CRUZEIRO_LIFE", modules("assets", "telemedicine"))).toBe("plans");
  });
});

describe("DashboardPage genérico e textos", () => {
  const modules =
    (...enabled: PlatformModule[]) =>
    (module: PlatformModule) =>
      enabled.includes(module);

  it("usa o painel de contratos para parceiros sem planos funerários", () => {
    expect(resolveDashboardKind("OUTRO", modules("contracts", "billing"))).toBe("flow");
    expect(resolveDashboardKind("OUTRO", modules("funeral_assistance"))).toBe("plans");
    expect(resolveDashboardKind("CRUZEIRO_LIFE", modules("contracts"))).toBe("plans");
  });

  it("concorda o plural e esconde indicadores de módulos desligados", () => {
    expect(pluralize(1, "parcela vencida", "parcelas vencidas")).toBe("1 parcela vencida");
    expect(pluralize(0, "parcela vencida", "parcelas vencidas")).toBe("0 parcelas vencidas");
    expect(pluralize(2, "parcela vencida", "parcelas vencidas")).toBe("2 parcelas vencidas");
    const metrics = [
      { label: "Vendas parceladas" },
      { label: "Imóveis alugados" },
      { label: "Veículos locados" },
      { label: "Recebíveis em aberto" },
    ];
    expect(
      visibleAssetMetrics(metrics, modules("vehicle_sales", "vehicle_rentals")).map((m) => m.label),
    ).toEqual(["Vendas parceladas", "Veículos locados", "Recebíveis em aberto"]);
  });
});
