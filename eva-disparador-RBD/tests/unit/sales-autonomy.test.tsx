import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { SalesAutonomyCard } from "@/components/eva/ads/AdsPerformancePanel";
import { parseSalesAutonomyReport } from "@/lib/eva/sales-autonomy";
import {
  leadIdFromTransfer,
  recordSalesHandoff,
  salesHandoffReason,
} from "../../supabase/functions/_shared/sales-handoff-ledger";

const rpc = vi.hoisted(() => vi.fn());
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc } }));
vi.mock("@/components/eva/RoasPanel", () => ({ ManualSpendForm: () => null }));

afterEach(() => {
  cleanup();
  rpc.mockReset();
});

function renderCard() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <SalesAutonomyCard empresaId="e1" start="2026-10-01" end="2026-10-31" />
    </QueryClientProvider>,
  );
}

describe("parseSalesAutonomyReport", () => {
  it("lê o contrato e ignora lixo", () => {
    const r = parseSalesAutonomyReport({
      period: { start: "2026-10-01", end: "2026-10-31" },
      paid_sales: 4,
      alone: 3,
      handed: 1,
      autonomy_rate: 0.75,
      revenue_alone_cents: 30000,
      handoff_reasons: [{ reason: "modelo", count: 2 }, { reason: "", count: 1 }, null],
    });
    expect(r.autonomyRate).toBe(0.75);
    expect(r.reasons).toEqual([{ reason: "modelo", count: 2 }]);
    expect(r.revenueHandedCents).toBe(0);
  });
  it("resposta inválida vira zeros e taxa nula", () => {
    const r = parseSalesAutonomyReport("x");
    expect(r.paidSales).toBe(0);
    expect(r.autonomyRate).toBeNull();
  });
});

describe("SalesAutonomyCard", () => {
  it("mostra vendas sozinhas e passadas", async () => {
    rpc.mockResolvedValue({
      data: {
        paid_sales: 4,
        alone: 3,
        handed: 1,
        autonomy_rate: 0.75,
        handoff_reasons: [{ reason: "empresa_5_ou_mais_vidas", count: 2 }],
      },
      error: null,
    });
    renderCard();
    await waitFor(() => expect(screen.getByTestId("sales-rate").textContent).toBe("75%"));
    expect(screen.getByTestId("sales-alone").textContent).toBe("3");
    expect(screen.getByText("Empresa com 5 ou mais vidas")).toBeTruthy();
  });
  it("estado vazio sem vendas", async () => {
    rpc.mockResolvedValue({ data: { paid_sales: 0 }, error: null });
    renderCard();
    await waitFor(() => expect(screen.getByTestId("sales-autonomy-empty")).toBeTruthy());
  });
  it("estado de erro", async () => {
    rpc.mockResolvedValue({ data: null, error: { message: "boom" } });
    renderCard();
    await waitFor(() => expect(screen.getByTestId("sales-autonomy-error")).toBeTruthy());
  });
});

describe("recordSalesHandoff", () => {
  const client = (error: unknown, spy = vi.fn()) => ({
    spy,
    db: {
      from: () => ({
        insert: (v: Record<string, unknown>) => {
          spy(v);
          return Promise.resolve({ error });
        },
      }),
    },
  });

  it("grava sales.handoff sem dado pessoal", async () => {
    const { db, spy } = client(null);
    const ok = await recordSalesHandoff(db, {
      empresaId: "e1",
      leadId: "l1",
      conversationId: "c1",
      reason: "familia_acima_do_portal",
    });
    expect(ok).toBe(true);
    const row = spy.mock.calls[0][0];
    expect(row.event_type).toBe("sales.handoff");
    expect(row.aggregate_type).toBe("client");
    expect(row.aggregate_id).toBe("l1");
    expect((row.payload as { reason: string }).reason).toBe("familia_acima_do_portal");
    expect(JSON.stringify(row)).not.toMatch(/phone|cpf|name/i);
  });
  it("motivo ausente vira modelo", () => {
    expect(salesHandoffReason(null)).toBe("modelo");
    expect(salesHandoffReason("Nome Do Cliente!")).toBe("modelo");
  });
  it("sem lead não grava; erro e exceção não lançam", async () => {
    const a = client(null);
    expect(
      await recordSalesHandoff(a.db, {
        empresaId: "e1",
        leadId: null,
        conversationId: "c1",
        reason: null,
      }),
    ).toBe(false);
    expect(a.spy).not.toHaveBeenCalled();
    const b = client({ message: "x" });
    expect(
      await recordSalesHandoff(b.db, {
        empresaId: "e1",
        leadId: "l1",
        conversationId: "c1",
        reason: null,
      }),
    ).toBe(false);
    const boom = {
      from: () => {
        throw new Error("down");
      },
    };
    expect(
      await recordSalesHandoff(boom, {
        empresaId: "e1",
        leadId: "l1",
        conversationId: "c1",
        reason: null,
      }),
    ).toBe(false);
  });
  it("leadIdFromTransfer", () => {
    expect(leadIdFromTransfer({ id: "l1" })).toBe("l1");
    expect(leadIdFromTransfer(null)).toBeNull();
  });
});
