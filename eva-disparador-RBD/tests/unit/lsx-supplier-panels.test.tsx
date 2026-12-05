import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  LsxConnectionLines,
  LsxCostPanel,
  LsxFailuresPanel,
  LsxLivesPanel,
  LsxRoutinesPanel,
} from "@/components/integrations/LsxSupplierPanels";
import { useLsxSupplierStatus } from "@/components/integrations/use-lsx-supplier";

const mocks = vi.hoisted(() => ({
  status: null as unknown,
  error: null as Error | null,
  setFlag: vi.fn(async (_input: unknown) => undefined),
}));

vi.mock("@/lib/eva/lsx-supplier", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/lsx-supplier")>();
  return {
    ...actual,
    fetchLsxSupplierStatus: vi.fn(async () => {
      if (mocks.error) throw mocks.error;
      return actual.parseLsxSupplierStatus(mocks.status);
    }),
    setLsxRoutineFlag: (input: unknown) => mocks.setFlag(input),
  };
});
vi.mock("@/components/eva/LsxReferenceEditor", () => ({
  LsxReferenceEditor: () => <div data-testid="stub-editor" />,
  LsxReferenceList: () => <div data-testid="stub-list" />,
}));
vi.mock("@/components/eva/LsxNewTierForm", () => ({
  LsxNewTierForm: () => <div data-testid="stub-new-tier" />,
}));

const routine = (key: string, flagKey: string, patch: Record<string, unknown> = {}) => ({
  key,
  flagKey,
  enabled: false,
  flagUpdatedAt: null,
  lastRunAt: null,
  openFailures: 0,
  pending: 0,
  ...patch,
});

const statusFor = (diretoria: boolean) => ({
  empresaId: "empresa-1",
  diretoria,
  generatedAt: "2026-10-27T12:00:00Z",
  lastSyncAt: "2026-10-27T11:00:00Z",
  routines: [
    routine("status_autoapply", "eva.lsx_status_autoapply", { lastRunAt: "2026-10-27T11:00:00Z" }),
    routine("profile_mirror", "eva.clinic_lsx_phone_mirror", { enabled: true, pending: 2 }),
    routine("patient_import", "eva.clinic_lsx_import", { openFailures: 1 }),
    routine("profile_import", "eva.clinic_lsx_profile_import"),
    routine("courtesy_sync", "eva.clinic_courtesy"),
    routine("trial_sync", "eva.clinic_trial"),
    routine("daily_reconciliation", "eva.finance_daily_reconciliation"),
  ],
  lastImport: {
    mode: "DRY_RUN",
    status: "COMPLETED",
    finishedAt: "2026-10-26T10:00:00Z",
    providerCount: 33,
    missingCount: 0,
    pagesRead: 1,
  },
  lives: {
    byStatus: {
      PAGANTE: { eva: 5, lsxActive: 4, lsxInactive: 1, lsxUnknown: 0 },
      CORTESIA: { eva: 32, lsxActive: 32, lsxInactive: 0, lsxUnknown: 0 },
      DEGUSTACAO: { eva: 2, lsxActive: 0, lsxInactive: 0, lsxUnknown: 2 },
    },
    bound: 39,
    evaActive: 39,
    lsxActive: 36,
    lsxInactive: 1,
    lsxUnknown: 2,
    divergent: 1,
    truncated: false,
  },
  cost: {
    coveredLives: 13,
    tier: {
      tierCode: "UNDER_500",
      minLives: 0,
      maxLives: 499,
      costPerLifeCents: 690,
      effectiveFrom: "2026-10-16",
    },
    estimatedMonthlyCents: 8970,
  },
  reconciliation: {
    reportDate: "2026-10-27",
    generatedAt: "2026-10-27T09:00:00Z",
    lsxDivergences: 2,
  },
  failures: [
    { source: "import", code: "lsx_unavailable", at: "2026-10-26T10:00:00Z" },
    { source: "sync", code: "sync_unknown", at: "2026-10-26T09:00:00Z" },
  ],
});

type Part = "cost" | "lives" | "routines" | "failures" | "connection";

function Harness({ part }: { part: Part }) {
  const query = useLsxSupplierStatus("empresa-1");
  if (part === "cost") return <LsxCostPanel empresaId="empresa-1" query={query} />;
  if (part === "lives") return <LsxLivesPanel query={query} />;
  if (part === "routines") return <LsxRoutinesPanel empresaId="empresa-1" query={query} />;
  if (part === "connection") return <LsxConnectionLines query={query} />;
  return <LsxFailuresPanel query={query} />;
}

function view(part: Part) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <Harness part={part} />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  mocks.error = null;
  mocks.status = statusFor(true);
  mocks.setFlag.mockClear();
});
afterEach(cleanup);

describe("LSX como fornecedor: telas", () => {
  it("custo: referência por vida, vidas cobertas e custo mensal estimado; a Diretoria edita", async () => {
    view("cost");
    const cost = await screen.findByTestId("lsx-cost");
    const text = () => (cost.textContent ?? "").replace(/\u00a0/g, " ");
    await waitFor(() => expect(text()).toContain("R$ 6,90"));
    expect(text()).toContain("R$ 89,70");
    expect(text()).toContain("13");
    expect(screen.getByTestId("stub-editor")).toBeTruthy();
    expect(screen.getByTestId("stub-new-tier")).toBeTruthy();
  });

  it("custo: quem não é da Diretoria só lê as faixas", async () => {
    mocks.status = statusFor(false);
    view("cost");
    await screen.findByText("Só a Diretoria altera as faixas.");
    expect(screen.getByTestId("stub-list")).toBeTruthy();
    expect(screen.queryByTestId("stub-editor")).toBeNull();
    expect(screen.queryByTestId("stub-new-tier")).toBeNull();
  });

  it("custo: sem referência aprovada não inventa estimativa", async () => {
    mocks.status = {
      ...statusFor(true),
      cost: { coveredLives: 4, tier: null, estimatedMonthlyCents: null },
    };
    view("cost");
    await screen.findByText("Aprove uma referência para estimar");
    expect(screen.getByText("Sem referência aprovada")).toBeTruthy();
  });

  it("fatura: abaixo do mínimo mostra o mínimo, vencimento dia 25 do mês seguinte ao uso", async () => {
    const base = statusFor(true);
    mocks.status = {
      ...base,
      cost: {
        ...base.cost,
        invoice: {
          competenceMonth: "2026-10-01",
          dueDate: "2026-11-25",
          dueDay: 25,
          amountCents: 345000,
          variableCents: 8970,
          minimumCents: 345000,
          minimumApplied: true,
          posted: false,
        },
      },
    };
    view("cost");
    const invoice = await screen.findByTestId("lsx-invoice");
    const text = () => (invoice.textContent ?? "").replace(/\u00a0/g, " ");
    await waitFor(() => expect(text()).toContain("25/11/2026"));
    expect(text()).toContain("outubro de 2026");
    expect(text()).toContain("R$ 3.450,00");
    expect(text()).toContain("Abaixo do mínimo");
    expect(screen.queryByTestId("lsx-minimum-form")).toBeNull();
  });

  it("fatura: acima do mínimo mostra o valor real", async () => {
    const base = statusFor(true);
    mocks.status = {
      ...base,
      cost: {
        ...base.cost,
        invoice: {
          competenceMonth: "2026-10-01",
          dueDate: "2026-11-25",
          dueDay: 25,
          amountCents: 414000,
          variableCents: 414000,
          minimumCents: 345000,
          minimumApplied: false,
          posted: true,
        },
      },
    };
    view("cost");
    const invoice = await screen.findByTestId("lsx-invoice");
    await waitFor(() =>
      expect((invoice.textContent ?? "").replace(/\u00a0/g, " ")).toContain("R$ 4.140,00"),
    );
    expect(invoice.textContent).toContain("Acima do mínimo");
    expect(invoice.textContent).toContain("Já lançada no razão");
    expect(invoice.textContent).toContain("Ainda não está em contas a pagar");
    expect(screen.getByRole("button", { name: "Atualizar contas a pagar da LSX" })).toBeTruthy();
  });

  it("fatura: mostra que já está em contas a pagar", async () => {
    const base = statusFor(false);
    mocks.status = {
      ...base,
      cost: {
        ...base.cost,
        invoice: {
          competenceMonth: "2026-10-01",
          dueDate: "2026-11-25",
          dueDay: 25,
          amountCents: 345000,
          variableCents: 8970,
          minimumCents: 345000,
          minimumApplied: true,
          posted: false,
          payableStatus: "pending",
        },
      },
    };
    view("cost");
    const invoice = await screen.findByTestId("lsx-invoice");
    await waitFor(() => expect(invoice.textContent).toContain("Em contas a pagar"));
    expect(screen.queryByRole("button", { name: "Atualizar contas a pagar da LSX" })).toBeNull();
  });

  it("fatura: sem mínimo cadastrado a Diretoria vê o formulário com 500 vidas × R$ 6,90", async () => {
    view("cost");
    const form = await screen.findByTestId("lsx-minimum-form");
    expect((form.textContent ?? "").replace(/\u00a0/g, " ")).toContain("R$ 3.450,00");
    expect((screen.getByLabelText("Mínimo mensal (R$)") as HTMLInputElement).value).toBe(
      "3.450,00",
    );
  });

  it("fatura: quem não é da Diretoria não vê o formulário", async () => {
    mocks.status = statusFor(false);
    view("cost");
    await screen.findByText("O mínimo mensal da LSX ainda não foi cadastrado.");
    expect(screen.queryByTestId("lsx-minimum-form")).toBeNull();
  });

  it("vidas: Eva x LSX por status, diferenças e atalhos", async () => {
    view("lives");
    const rows = await screen.findByTestId("lsx-lives-rows");
    expect(within(rows).getByText("Pagante")).toBeTruthy();
    expect(within(rows).getByText("Cortesia")).toBeTruthy();
    expect(within(rows).getByText("Degustação")).toBeTruthy();
    expect(rows.textContent).toContain("32 na Eva · 32 ativas na LSX");
    expect(rows.textContent).toContain("2 sem confirmação");
    expect(screen.getByText("Diferentes entre os dois").nextSibling?.textContent).toBe("1");
    expect(screen.getByText(/2 diferenças com a LSX/)).toBeTruthy();
    expect(
      screen.getByRole("link", { name: /Ver a conciliação no Financeiro/ }).getAttribute("href"),
    ).toBe("/financeiro");
    expect(screen.getByRole("link", { name: /Abrir os clientes/ }).getAttribute("href")).toBe(
      "/crm/clientes",
    );
  });

  it("vidas: sem vínculo mostra um estado vazio claro", async () => {
    mocks.status = {
      ...statusFor(true),
      lives: {
        byStatus: {},
        bound: 0,
        evaActive: 0,
        lsxActive: 0,
        lsxInactive: 0,
        lsxUnknown: 0,
        divergent: 0,
      },
      reconciliation: null,
    };
    view("lives");
    await screen.findByText(/Nenhum paciente ligado à LSX ainda/);
    expect(screen.getByText(/Ainda não há conciliação diária/)).toBeTruthy();
  });

  it("rotinas: cada uma com estado e última execução, e a fonte única de especialidades", async () => {
    view("routines");
    const list = await screen.findByTestId("lsx-routines");
    for (const key of [
      "status_autoapply",
      "profile_mirror",
      "patient_import",
      "profile_import",
      "courtesy_sync",
      "trial_sync",
      "daily_reconciliation",
      "specialties",
    ]) {
      expect(within(list).getByTestId(`lsx-routine-${key}`)).toBeTruthy();
    }
    const importRow = screen.getByTestId("lsx-routine-patient_import");
    expect(importRow.textContent).toContain("Importar pacientes da LSX");
    expect(importRow.textContent).toContain("1 falha em aberto");
    expect(importRow.textContent).toContain("simulação");
    expect(importRow.textContent).toContain("33 paciente(s) na LSX");
    expect(screen.getByTestId("lsx-routine-profile_mirror").textContent).toContain("2 na fila");
    expect(screen.getByTestId("lsx-routine-specialties").textContent).toContain("Sempre ligada");
    expect(within(screen.getByTestId("lsx-routine-specialties")).queryByRole("switch")).toBeNull();
    // Nada liga sozinho.
    expect(mocks.setFlag).not.toHaveBeenCalled();
  });

  it("rotinas: ligar pede motivo e só então grava a chave certa", async () => {
    view("routines");
    const toggle = await screen.findByRole("switch", {
      name: "Importar pacientes da LSX: desligada",
    });
    fireEvent.click(toggle);
    await screen.findByText("Ligar a rotina");
    fireEvent.click(screen.getByRole("button", { name: "Ligar" }));
    await screen.findByText("Escreva o motivo (pelo menos 5 letras).");
    expect(mocks.setFlag).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Aplicar a importação dos 33 pacientes" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Ligar" }));
    await waitFor(() => expect(mocks.setFlag).toHaveBeenCalledOnce());
    expect(mocks.setFlag.mock.calls[0]?.[0]).toEqual({
      empresaId: "empresa-1",
      flagKey: "eva.clinic_lsx_import",
      enabled: true,
      reason: "Aplicar a importação dos 33 pacientes",
    });
  });

  it("rotinas: desligar uma rotina ligada grava enabled=false", async () => {
    view("routines");
    fireEvent.click(
      await screen.findByRole("switch", { name: "Espelhar nome, e-mail e telefone: ligada" }),
    );
    await screen.findByText("Desligar a rotina");
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Pausa para conferir" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Desligar" }));
    await waitFor(() => expect(mocks.setFlag).toHaveBeenCalledOnce());
    expect(mocks.setFlag.mock.calls[0]?.[0]).toMatchObject({
      flagKey: "eva.clinic_lsx_phone_mirror",
      enabled: false,
    });
  });

  it("rotinas: quem não é da Diretoria não vê chave para mexer", async () => {
    mocks.status = statusFor(false);
    view("routines");
    await screen.findByText("Só a Diretoria liga e desliga as rotinas.");
    expect(screen.queryAllByRole("switch")).toHaveLength(0);
  });

  it("falhas: frases curtas, sem dado pessoal; vazio é uma frase tranquila", async () => {
    const { unmount } = view("failures");
    const list = await screen.findByTestId("lsx-failures");
    expect(list.textContent).toContain("A LSX está fora do ar ou instável");
    expect(list.textContent).toContain("Ativação e suspensão");
    expect(list.textContent).not.toMatch(/\d{3}\.?\d{3}\.?\d{3}|@|sync_unknown|lsx_unavailable/);
    unmount();
    mocks.status = { ...statusFor(true), failures: [] };
    view("failures");
    await screen.findByText("Nenhuma falha recente com a LSX.");
  });

  it("conexão: última sincronização e erros recentes", async () => {
    view("connection");
    await waitFor(() =>
      expect(screen.getByText("Erros recentes").nextSibling?.textContent).toContain("2"),
    );
    expect(screen.getByText("Última sincronização")).toBeTruthy();
  });

  it("quando a leitura falha, mostra o motivo e deixa tentar de novo", async () => {
    mocks.error = new Error("Você não tem acesso a esta tela.");
    view("routines");
    await screen.findByRole("alert");
    expect(screen.getByText("Você não tem acesso a esta tela.")).toBeTruthy();
    expect(screen.getByRole("button", { name: "Tentar de novo" })).toBeTruthy();
  });
});
