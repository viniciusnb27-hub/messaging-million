import { describe, expect, it } from "vitest";
import { normalizeEvaFinanceCentersSummary } from "@/lib/eva/v11/finance-centers";

describe("finance centers read model", () => {
  it("normalizes the RPC payload into an operational view model", () => {
    const view = normalizeEvaFinanceCentersSummary({
      centers: [
        {
          id: "profit-1",
          kind: "profit",
          code: "200",
          name: "Receita recorrente",
          businessUnitId: "unit-1",
          active: true,
        },
        {
          id: "cost-1",
          kind: "cost",
          code: "100",
          name: "Operacao",
          parentCenterId: "root-1",
          businessUnitId: "unit-1",
          active: true,
        },
      ],
    });

    expect(view.centers.map((center) => center.id)).toEqual(["cost-1", "profit-1"]);
    expect(view.centers[0]).toMatchObject({
      kindLabel: "Centro de custo",
      parentCenterId: "root-1",
    });
    expect(view).toMatchObject({
      activeCount: 2,
      costCenterCount: 1,
      profitCenterCount: 1,
      linkedBusinessUnitCount: 1,
    });
  });

  it("drops malformed and duplicate entries without inventing financial data", () => {
    const view = normalizeEvaFinanceCentersSummary({
      centers: [
        { id: "", kind: "cost", code: "001", name: "Ignorado", active: true },
        { id: "center-1", kind: "unexpected", code: "", name: "", active: false },
        { id: "center-1", kind: "profit", code: "002", name: "Duplicado", active: true },
      ],
    });

    expect(view.centers).toEqual([
      expect.objectContaining({
        id: "center-1",
        kind: "other",
        code: "Sem codigo",
        name: "Centro sem nome",
        active: false,
      }),
    ]);
    expect(view.activeCount).toBe(0);
  });
  it("fails safely when the centers collection is malformed", () => {
    const view = normalizeEvaFinanceCentersSummary({ centers: {} as never });

    expect(view.centers).toEqual([]);
    expect(view.activeCount).toBe(0);
  });
});
