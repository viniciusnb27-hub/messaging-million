import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("finance cash command-center contract", () => {
  it("registers cash as a dedicated page rather than the generic auto module", async () => {
    const [routes, pages, cashPage] = await Promise.all([
      readProjectFile("src/lib/eva/v11/planned-routes.tsx"),
      readProjectFile("src/lib/eva/v11/planned-route-pages.ts"),
      readProjectFile("src/pages/v11/finance-workspace/FinanceCashV11Page.tsx"),
    ]);
    const cash = EVA_V11_MODULES.find((module) => module.key === "finance.cash");

    expect(cash).toMatchObject({
      path: "/financeiro/fluxo-caixa",
      title: "Fluxo de Caixa",
      capability: "finance.cash.read",
      flag: "eva.finance_cash",
    });
    expect(pages.replace(/\s+/g, " ")).toContain(
      'export const FinanceCashV11Page = lazy( () => import("@/pages/v11/finance-workspace/FinanceCashV11Page"), );',
    );
    expect(routes).toContain('["finance.cash", <FinanceCashV11Page />]');
    expect(routes).toContain("const content = implemented.get(module.key) ?? <V11ModuleScaffold");
    expect(cashPage).toMatch(/title="[^"\n]+"/);
  });

  it("keeps the period when navigation enters the cash deep link", async () => {
    const [management, cashPage] = await Promise.all([
      readProjectFile("src/pages/v11/finance-workspace/FinanceManagementV11Page.tsx"),
      readProjectFile("src/pages/v11/finance-workspace/FinanceCashV11Page.tsx"),
    ]);

    expect(management).toContain('href: "/financeiro/fluxo-caixa?dias=30"');
    expect(cashPage).toContain("useSearchParams");
    expect(cashPage).toContain("new URLSearchParams(searchParams)");
    expect(cashPage).toContain("setSearchParams(next, { replace: true })");
    expect(cashPage).not.toMatch(/p_period_(start|end)/);
  });

  it("keeps cash labels in Portuguese and does not leak engineering vocabulary", async () => {
    const cashPage = await readProjectFile(
      "src/pages/v11/finance-workspace/FinanceCashV11Page.tsx",
    );

    expect(cashPage).not.toMatch(
      /["'](?:Cash Flow|Forecast|Runway|Freshness|Read model ativo|Command Center|Ledger)["']/,
    );
  });

  it("is a read-only cash view with no external-provider or mutation path", async () => {
    const cashPage = await readProjectFile(
      "src/pages/v11/finance-workspace/FinanceCashV11Page.tsx",
    );

    expect(cashPage).toContain('name: "eva_cash_forecast"');
    expect(cashPage).not.toMatch(
      /useMutation|callEvaV11Command|submitFinance|reviewFinancial|reverseApproved/i,
    );
    expect(cashPage).not.toMatch(
      /(?:^|[^\w])fetch\s*\(|axios|https?:\/\/|supabase\.functions\.invoke|createClient|(?:Asaas|Pix|Stripe|UAZAPI|ElevenLabs)\s*\(/i,
    );
  });
});
