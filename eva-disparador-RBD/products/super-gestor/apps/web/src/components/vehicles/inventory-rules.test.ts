import { describe, expect, it } from "vitest";
import {
  addDays,
  assetStatusFromInventory,
  canStartSale,
  canTransition,
  centsToInput,
  daysInStock,
  distinctMakes,
  emptyInventoryFilters,
  estimateMargin,
  filterInventory,
  formatBasisPoints,
  inStockAgeBand,
  inventoryStatusFromAsset,
  inventoryStatuses,
  matchesPlate,
  nextStatuses,
  parseMoneyInput,
  roundDivide,
  saleOperationPath,
  sumPreparationCosts,
  todayInSaoPaulo,
  validatePriceDraft,
  validateReservationDraft,
  type InventoryFilterable,
  type InventoryStatus,
} from "./inventory-rules";

describe("status de estoque", () => {
  it("mapeia o status do ativo como app.vehicle_inventory_status", () => {
    expect(inventoryStatusFromAsset("AVAILABLE")).toBe("DISPONIVEL");
    expect(inventoryStatusFromAsset("RESERVED")).toBe("RESERVADO");
    expect(inventoryStatusFromAsset("SOLD")).toBe("VENDIDO");
    expect(inventoryStatusFromAsset("RENTED")).toBe("ALUGADO");
    expect(inventoryStatusFromAsset("LEASED")).toBe("ALUGADO");
    expect(inventoryStatusFromAsset("MAINTENANCE")).toBe("MANUTENCAO");
    expect(inventoryStatusFromAsset("INACTIVE")).toBe("INATIVO");
    expect(inventoryStatusFromAsset("UNKNOWN")).toBeNull();
    expect(inventoryStatusFromAsset(null)).toBeNull();
  });

  it("ida e volta entre status de estoque e do ativo é coerente", () => {
    for (const status of inventoryStatuses) {
      expect(inventoryStatusFromAsset(assetStatusFromInventory(status))).toBe(status);
    }
  });
});

describe("transições de status", () => {
  const allowed: Array<[InventoryStatus, InventoryStatus]> = [
    ["DISPONIVEL", "RESERVADO"],
    ["DISPONIVEL", "VENDIDO"],
    ["DISPONIVEL", "ALUGADO"],
    ["DISPONIVEL", "MANUTENCAO"],
    ["DISPONIVEL", "INATIVO"],
    ["RESERVADO", "DISPONIVEL"],
    ["RESERVADO", "VENDIDO"],
    ["ALUGADO", "DISPONIVEL"],
    ["ALUGADO", "MANUTENCAO"],
    ["MANUTENCAO", "DISPONIVEL"],
    ["MANUTENCAO", "INATIVO"],
    ["INATIVO", "DISPONIVEL"],
  ];

  it("aceita exatamente a matriz de app.vehicle_inventory_transition_allowed", () => {
    for (const from of inventoryStatuses) {
      for (const to of inventoryStatuses) {
        const expected = allowed.some(([a, b]) => a === from && b === to);
        expect(canTransition(from, to), `${from} -> ${to}`).toBe(expected);
      }
    }
  });

  it("vendido é terminal e ninguém transita para o mesmo status", () => {
    expect(nextStatuses("VENDIDO")).toEqual([]);
    for (const status of inventoryStatuses) expect(canTransition(status, status)).toBe(false);
  });

  it("só reserva o que está disponível e só vende o disponível", () => {
    expect(canTransition("ALUGADO", "RESERVADO")).toBe(false);
    expect(canTransition("MANUTENCAO", "RESERVADO")).toBe(false);
    expect(canStartSale("DISPONIVEL")).toBe(true);
    expect(canStartSale("RESERVADO")).toBe(false);
    expect(canStartSale("VENDIDO")).toBe(false);
  });
});

describe("dias em estoque", () => {
  it("conta da entrada até hoje", () => {
    expect(daysInStock("2026-10-01", null, "2026-10-17")).toBe(16);
    expect(daysInStock("2026-10-17", null, "2026-10-17")).toBe(0);
  });

  it("congela na data de saída do veículo vendido", () => {
    expect(daysInStock("2026-08-01", "2026-09-15", "2026-10-17")).toBe(45);
  });

  it("atravessa o horário de verão e anos bissextos sem erro de fuso", () => {
    expect(daysInStock("2028-02-01", null, "2028-03-01")).toBe(29);
    expect(daysInStock("2025-12-31", null, "2026-12-31")).toBe(365);
  });

  it("nunca fica negativo", () => {
    expect(daysInStock("2026-10-20", null, "2026-10-17")).toBe(0);
  });

  it("recusa data inválida", () => {
    expect(() => daysInStock("2026-02-30", null, "2026-10-17")).toThrow();
  });

  it("classifica nas faixas do filtro", () => {
    expect(inStockAgeBand(30, "UP_TO_30")).toBe(true);
    expect(inStockAgeBand(31, "UP_TO_30")).toBe(false);
    expect(inStockAgeBand(31, "31_TO_60")).toBe(true);
    expect(inStockAgeBand(90, "61_TO_90")).toBe(true);
    expect(inStockAgeBand(91, "OVER_90")).toBe(true);
    expect(inStockAgeBand(400, "ALL")).toBe(true);
  });

  it("calcula hoje no fuso de São Paulo", () => {
    // 02:30 UTC de 18/10 ainda é 17/10 em São Paulo (UTC-3).
    expect(todayInSaoPaulo(new Date("2026-10-18T02:30:00Z"))).toBe("2026-10-17");
    expect(addDays("2026-10-17", 30)).toBe("2026-11-16");
  });
});

describe("custos de preparação", () => {
  const entry = "2026-09-01";

  it("soma despesas do veículo desde a entrada, sem canceladas e sem multas", () => {
    const total = sumPreparationCosts(
      [
        { category: "MAINTENANCE", status: "PAID", amountCents: 45_000n, date: "2026-09-03" },
        { category: "REPAIR", status: "OPEN", amountCents: 120_000n, date: "2026-09-10" },
        { category: "LICENSING", status: "PAID", amountCents: 30_000n, date: null },
        { category: "MAINTENANCE", status: "CANCELLED", amountCents: 99_000n, date: "2026-09-05" },
        { category: "FINE", status: "PAID", amountCents: 29_347n, date: "2026-09-06" },
        { category: "MAINTENANCE", status: "PAID", amountCents: 10_000n, date: "2026-08-20" },
        { category: "PROPERTY_TAX", status: "PAID", amountCents: 5_000n, date: "2026-09-06" },
      ],
      entry,
    );
    expect(total).toBe(195_000n);
  });

  it("sem data de entrada conta todas as despesas elegíveis", () => {
    expect(
      sumPreparationCosts(
        [{ category: "TAX", status: "OPEN", amountCents: 1_000n, date: "2020-01-01" }],
        null,
      ),
    ).toBe(1_000n);
  });
});

describe("margem estimada", () => {
  it("anunciado menos compra e preparação, em pontos-base do anunciado", () => {
    const result = estimateMargin({
      purchasePriceCents: 6_150_000n,
      listedPriceCents: 7_490_000n,
      minimumPriceCents: 7_100_000n,
      preparationCostCents: 185_000n,
    });
    expect(result.totalCostCents).toBe(6_335_000n);
    expect(result.estimatedMarginCents).toBe(1_155_000n);
    // 1.155.000 / 7.490.000 = 15,42% -> 1542 bp
    expect(result.estimatedMarginBasisPoints).toBe(1542);
    expect(result.minimumMarginCents).toBe(765_000n);
  });

  it("margem negativa arredonda para longe do zero como round() do Postgres", () => {
    const result = estimateMargin({
      purchasePriceCents: 7_000_000n,
      listedPriceCents: 7_350_000n,
      preparationCostCents: 450_000n,
    });
    expect(result.estimatedMarginCents).toBe(-100_000n);
    // -100.000 / 7.350.000 = -1,3605% -> -136 bp
    expect(result.estimatedMarginBasisPoints).toBe(-136);
    expect(roundDivide(-5n, 10n)).toBe(-1n);
    expect(roundDivide(5n, 10n)).toBe(1n);
    expect(roundDivide(-4n, 10n)).toBe(0n);
  });

  it("sem preço anunciado não há margem; sem compra conta só a preparação", () => {
    expect(
      estimateMargin({
        purchasePriceCents: 100n,
        listedPriceCents: null,
        preparationCostCents: 0n,
      }),
    ).toEqual({
      totalCostCents: 100n,
      estimatedMarginCents: null,
      estimatedMarginBasisPoints: null,
      minimumMarginCents: null,
    });
    expect(
      estimateMargin({
        purchasePriceCents: null,
        listedPriceCents: 10_000n,
        preparationCostCents: 2_500n,
      }).estimatedMarginBasisPoints,
    ).toBe(7500);
  });

  it("formata pontos-base em porcentagem", () => {
    expect(formatBasisPoints(1542)).toBe("15,4%");
    expect(formatBasisPoints(null)).toBe("—");
  });
});

describe("validação dos formulários", () => {
  const today = "2026-10-17";

  it("preço: anunciado obrigatório e mínimo até o anunciado", () => {
    expect(
      validatePriceDraft(
        {
          listedPriceCents: null,
          minimumPriceCents: null,
          purchasePriceCents: null,
          stockEntryDate: today,
        },
        today,
      ),
    ).toEqual({ listedPrice: "Informe o preço anunciado." });
    expect(
      validatePriceDraft(
        {
          listedPriceCents: 100n,
          minimumPriceCents: 101n,
          purchasePriceCents: 50n,
          stockEntryDate: today,
        },
        today,
      ),
    ).toHaveProperty("minimumPrice");
    expect(
      validatePriceDraft(
        {
          listedPriceCents: 100n,
          minimumPriceCents: 90n,
          purchasePriceCents: 50n,
          stockEntryDate: "2026-10-18",
        },
        today,
      ),
    ).toEqual({ stockEntryDate: "A entrada não pode ser no futuro." });
    expect(
      validatePriceDraft(
        {
          listedPriceCents: 100n,
          minimumPriceCents: 100n,
          purchasePriceCents: 0n,
          stockEntryDate: today,
        },
        today,
      ),
    ).toEqual({});
  });

  it("reserva: cliente, validade de hoje até 30 dias e veículo disponível", () => {
    expect(
      validateReservationDraft(
        { counterpartyId: "c1", reservedUntil: "2026-11-16" },
        "DISPONIVEL",
        today,
      ),
    ).toEqual({});
    expect(
      validateReservationDraft(
        { counterpartyId: "c1", reservedUntil: "2026-11-17" },
        "DISPONIVEL",
        today,
      ),
    ).toHaveProperty("reservedUntil");
    expect(
      validateReservationDraft(
        { counterpartyId: "c1", reservedUntil: "2026-10-16" },
        "DISPONIVEL",
        today,
      ),
    ).toHaveProperty("reservedUntil");
    expect(
      validateReservationDraft({ counterpartyId: "", reservedUntil: today }, "ALUGADO", today),
    ).toEqual({
      status: "Só veículo disponível pode ser reservado.",
      counterpartyId: "Selecione o cliente.",
    });
  });
});

describe("filtros e busca", () => {
  const base: InventoryFilterable = {
    inventoryStatus: "DISPONIVEL",
    make: "Chevrolet",
    model: "Onix",
    name: "Chevrolet Onix LT",
    code: "VEI-000201",
    plateMasked: "***2C41",
    listedPriceCents: 7_490_000n,
    daysInStock: 12,
  };
  const items: InventoryFilterable[] = [
    base,
    {
      ...base,
      code: "VEI-2",
      make: "Fiat",
      model: "Argo",
      name: "Fiat Argo Drive",
      plateMasked: "***4A18",
      inventoryStatus: "RESERVADO",
      listedPriceCents: 7_690_000n,
      daysInStock: 8,
    },
    {
      ...base,
      code: "VEI-3",
      make: "Toyota",
      model: "Corolla",
      name: "Toyota Corolla XEi",
      plateMasked: "***1D23",
      listedPriceCents: 11_290_000n,
      daysInStock: 96,
    },
    {
      ...base,
      code: "VEI-4",
      make: "Fiat",
      model: "Strada",
      name: "Fiat Strada",
      plateMasked: null,
      listedPriceCents: null,
      daysInStock: 21,
      inventoryStatus: "MANUTENCAO",
    },
  ];

  it("sem filtro devolve tudo", () => {
    expect(filterInventory(items, emptyInventoryFilters)).toHaveLength(4);
  });

  it("filtra por status, marca, preço e dias", () => {
    expect(
      filterInventory(items, { ...emptyInventoryFilters, status: "RESERVADO" }).map((i) => i.code),
    ).toEqual(["VEI-2"]);
    expect(filterInventory(items, { ...emptyInventoryFilters, make: "fiat" })).toHaveLength(2);
    expect(
      filterInventory(items, {
        ...emptyInventoryFilters,
        minPriceCents: 7_500_000n,
        maxPriceCents: 8_000_000n,
      }).map((i) => i.code),
    ).toEqual(["VEI-2"]);
    expect(
      filterInventory(items, { ...emptyInventoryFilters, stockAge: "OVER_90" }).map((i) => i.code),
    ).toEqual(["VEI-3"]);
  });

  it("busca por modelo sem acento e por placa mascarada", () => {
    expect(
      filterInventory(items, { ...emptyInventoryFilters, search: "corolla xei" }).map(
        (i) => i.code,
      ),
    ).toEqual(["VEI-3"]);
    expect(
      filterInventory(items, { ...emptyInventoryFilters, search: "ABC-1D23" }).map((i) => i.code),
    ).toEqual(["VEI-3"]);
    expect(
      filterInventory(items, { ...emptyInventoryFilters, search: "4a18" }).map((i) => i.code),
    ).toEqual(["VEI-2"]);
    expect(matchesPlate("***2C41", "ab")).toBe(false);
    expect(matchesPlate(null, "ABC1D23")).toBe(false);
  });

  it("lista marcas sem repetição e em ordem", () => {
    expect(distinctMakes(items)).toEqual(["Chevrolet", "Fiat", "Toyota"]);
  });
});

describe("utilitários", () => {
  it("converte valores monetários sem float", () => {
    expect(parseMoneyInput("R$ 45.900,00")).toBe(4_590_000n);
    expect(parseMoneyInput("45900")).toBe(4_590_000n);
    expect(parseMoneyInput("0,5")).toBe(50n);
    expect(parseMoneyInput("")).toBeNull();
    expect(() => parseMoneyInput("abc")).toThrow();
    expect(centsToInput(4_590_000n)).toBe("45.900,00");
    expect(centsToInput(null)).toBe("");
  });

  it("monta o link de venda com o veículo pré-selecionado", () => {
    expect(saleOperationPath("8a1f-uuid")).toBe(
      "/operacoes/nova?tipo=vehicle-sale&assetId=8a1f-uuid",
    );
  });
});
