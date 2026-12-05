import { describe, expect, it } from "vitest";
import {
  agreementKindLabel,
  assetStatusLabel,
  assetTypeLabel,
  contractStatusLabel,
  frequencyLabel,
  generalStatusLabel,
  humanizeStatusCode,
  installmentStatusLabel,
  leaseStatusLabel,
  normalizeStatusCode,
  originLabel,
  paymentMethodLabel,
  saleStatusLabel,
  statusLabel,
  transferStatusLabel,
} from "../src/lib/status-labels";
import {
  assetContracts,
  assetCustomers,
  assetReceivables,
  assets,
  propertyLeases,
  vehicleRentals,
  vehicleSales,
} from "../src/data/assets-mock-data";

describe("status-labels", () => {
  it("traduz venda com gênero feminino e tom correto", () => {
    expect(saleStatusLabel("ACTIVE")).toEqual({ label: "Ativa", tone: "success" });
    expect(saleStatusLabel("OVERDUE")).toEqual({ label: "Em atraso", tone: "danger" });
    expect(saleStatusLabel("COMPLETED")).toEqual({ label: "Concluída", tone: "success" });
    expect(saleStatusLabel("AWAITING_SIGNATURE").label).toBe("Aguardando assinatura");
  });

  it("traduz a transferência do veículo", () => {
    expect(transferStatusLabel("IN_PROGRESS")).toEqual({ label: "Em andamento", tone: "warning" });
    expect(transferStatusLabel("COMPLETED")).toEqual({ label: "Concluída", tone: "success" });
    expect(transferStatusLabel("BLOCKED").tone).toBe("danger");
    expect(transferStatusLabel("PENDING").label).toBe("Pendente");
  });

  it("traduz locação, parcela, contrato e ativo", () => {
    expect(leaseStatusLabel("ACTIVE").label).toBe("Ativa");
    expect(installmentStatusLabel("OPEN")).toEqual({ label: "Em aberto", tone: "info" });
    expect(installmentStatusLabel("PARTIALLY_PAID").label).toBe("Paga em parte");
    expect(installmentStatusLabel("OVERDUE").tone).toBe("danger");
    expect(contractStatusLabel("ACTIVE")).toEqual({ label: "Ativo", tone: "success" });
    expect(contractStatusLabel("PARTIALLY_SIGNED").label).toBe("Parcialmente assinado");
    expect(assetStatusLabel("AVAILABLE")).toEqual({ label: "Disponível", tone: "success" });
    expect(assetStatusLabel("MAINTENANCE").label).toBe("Em manutenção");
  });

  it("traduz frequência, forma de pagamento e tipo de ativo", () => {
    expect(frequencyLabel("WEEKLY").label).toBe("Semanal");
    expect(frequencyLabel("MONTHLY").label).toBe("Mensal");
    expect(paymentMethodLabel("CASH")).toEqual({ label: "À vista", tone: "success" });
    expect(paymentMethodLabel("INSTALLMENT").label).toBe("Parcelada");
    expect(paymentMethodLabel("PIX").label).toBe("Pix");
    expect(assetTypeLabel("VEHICLE").label).toBe("Veículo");
    expect(assetTypeLabel("PROPERTY").label).toBe("Imóvel");
    expect(agreementKindLabel("FIXED_INSTALLMENTS").label).toBe("Parcelas fixas");
    expect(originLabel("ASSET_AGREEMENT").label).toBe("Patrimônio");
  });

  it("cai no mapa geral quando o domínio não conhece o código", () => {
    expect(installmentStatusLabel("NOT_CONTRACTED").label).toBe("Não contratado");
    expect(generalStatusLabel("WAITING_CARENCY").label).toBe("Em carência");
  });

  it("devolve texto legível para código desconhecido", () => {
    expect(statusLabel("sale", "UNDER_REVIEW_BY_LEGAL")).toEqual({
      label: "Under review by legal",
      tone: "neutral",
    });
    expect(saleStatusLabel("NOVO")).toEqual({ label: "Novo", tone: "neutral" });
  });

  it("aceita variações de caixa, acento e separador", () => {
    expect(saleStatusLabel("active").label).toBe("Ativa");
    expect(generalStatusLabel("Não contratada").label).toBe("Não contratado");
    expect(generalStatusLabel("aguardando pagamento").tone).toBe("warning");
    expect(generalStatusLabel("in-progress").label).toBe("Em andamento");
    expect(normalizeStatusCode(" Em  Atraso ")).toBe("EM_ATRASO");
  });

  it("não quebra com valor vazio", () => {
    expect(saleStatusLabel(null)).toEqual({ label: "—", tone: "neutral" });
    expect(saleStatusLabel(undefined).label).toBe("—");
    expect(saleStatusLabel("").label).toBe("—");
    expect(humanizeStatusCode("")).toBe("—");
  });

  it("preserva texto que já está em português", () => {
    expect(humanizeStatusCode("Em dia")).toBe("Em dia");
    expect(humanizeStatusCode("Sem contrato")).toBe("Sem contrato");
  });

  it("os dados de demonstração de ativos não exibem código cru", () => {
    const shown = [
      ...assetContracts.map((row) => contractStatusLabel(row.status)),
      ...assetCustomers.map((row) => generalStatusLabel(row.status)),
      ...assets.map((row) => assetStatusLabel(row.status)),
      ...assets.map((row) => assetTypeLabel(row.type)),
      ...vehicleSales.map((row) => saleStatusLabel(row.status)),
      ...vehicleSales.map((row) => transferStatusLabel(row.transfer)),
      ...vehicleSales.map((row) => paymentMethodLabel(row.mode)),
      ...propertyLeases.map((row) => leaseStatusLabel(row.status)),
      ...vehicleRentals.map((row) => leaseStatusLabel(row.status)),
      ...vehicleRentals.map((row) => frequencyLabel(row.frequency)),
      ...assetReceivables.map((row) => installmentStatusLabel(row.status)),
    ];
    expect(shown.length).toBeGreaterThan(0);
    for (const item of shown) {
      expect(item.label).not.toMatch(/^[A-Z0-9_]+$/);
      expect(item.label).not.toContain("_");
    }
  });
});

describe("módulos, planos e integrações", () => {
  it("traduz todos os módulos da plataforma", async () => {
    const { PLATFORM_MODULES } = await import("@yatta/tenant-config");
    const { moduleLabel } = await import("../src/lib/status-labels");
    for (const module of PLATFORM_MODULES) {
      expect(moduleLabel(module), module).not.toMatch(/_/);
      expect(moduleLabel(module), module).not.toBe(module);
    }
    expect(moduleLabel("vehicle_sales")).toBe("Venda de veículos");
  });

  it("traduz planos e modos de integração", async () => {
    const { planLabel, integrationModeLabel, integrationProviderLabel } =
      await import("../src/lib/status-labels");
    expect(planLabel("BUSINESS_ASSETS")).toBe("Patrimônio e recebíveis");
    expect(planLabel("NOVO_PLANO")).toBe("Novo plano");
    expect(integrationModeLabel("FAKE").label).toBe("Simulado");
    expect(integrationModeLabel("SANDBOX").label).toBe("Homologação");
    expect(integrationModeLabel("PRODUCTION").label).toBe("Produção");
    expect(integrationModeLabel("LIVE").label).toBe("Produção");
    expect(integrationProviderLabel("MANUAL")).toBe("Manual (sem gateway)");
    expect(integrationProviderLabel("ASSINATURA")).toBe("Assinatura eletrônica");
    expect(generalStatusLabel("SAUDÁVEL").label).toBe("Saudável");
  });
});
