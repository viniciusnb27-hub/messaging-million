import { cleanup, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import { CompanyCLevelSpacePage, EvaSystemCLevelSpacePage } from "@/pages/v11/CLevelSpacesPage";
import type { OverviewBlock } from "@/hooks/useExecutiveOverview";

const state = vi.hoisted(() => ({
  ownerCLevel: true,
  capabilities: ["*"] as string[],
  readModels: {} as Record<string, unknown>,
  technology: null as OverviewBlock<unknown> | null,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: {
      empresaId: "company",
      userId: "owner",
      roles: ["c_level"],
      capabilities: state.capabilities,
      featureFlags: {},
      ownerCLevel: state.ownerCLevel,
    },
  }),
}));
vi.mock("@/hooks/useSelectedEmpresaName", () => ({
  useSelectedEmpresaName: () => "Grupo Yatta",
}));
vi.mock("@/lib/eva/revenda-client", () => ({
  useRevendaManagement: () => ({
    data: {
      revendas: [
        { id: "r1", active: true, sellerCount: 3 },
        { id: "r2", active: true, sellerCount: 1 },
        { id: "r3", active: false, sellerCount: 0 },
      ],
    },
    isLoading: false,
    isError: false,
  }),
}));
vi.mock("@/lib/eva/v11/api", () => ({
  useEvaV11ReadModel: ({ name }: { name: string }) => ({
    data: state.readModels[name] ?? null,
    isLoading: false,
    isError: false,
    isFetching: false,
    refetch: vi.fn(),
  }),
  readFinanceOperation: vi.fn(async () => ({ approvals: [] })),
}));
vi.mock("@/lib/eva/operating-core", () => ({
  useEvaOperatingWorkspace: () => ({
    data: {
      records: [
        {
          id: "r1",
          title: "Revisar preço do plano família",
          status: "OPEN",
          updated_at: "2026-10-15T12:00:00.000Z",
        },
      ],
    },
    isLoading: false,
  }),
  useEvaCommand: () => ({ mutate: vi.fn(), isPending: false }),
  fetchEvaProductByCode: vi.fn(),
}));
vi.mock("@/hooks/useExecutiveOverview", async () => {
  const actual = await vi.importActual<typeof import("@/hooks/useExecutiveOverview")>(
    "@/hooks/useExecutiveOverview",
  );
  return {
    ...actual,
    usePeopleBlock: () => ({
      enabled: true,
      isLoading: false,
      isError: false,
      data: { activePeople: 14, activeUnits: 3 },
      queries: [],
    }),
    useFinanceBlock: () => ({
      enabled: true,
      isLoading: false,
      isError: false,
      data: {
        dre: { managementResultCents: 400_000, netRevenueCents: 1_234_500 },
        center: null,
        pendingApprovals: 0,
      },
      queries: [],
    }),
    useTechnologyBlock: () => ({
      ...(state.technology ?? {
        enabled: true,
        isLoading: false,
        isError: false,
        data: {
          chips: { TOTAL: 6, ACTIVE: 5, AVAILABLE: 0, WARMING: 1, READY: 0, BLOCKED: 0 },
          devices: { total: 4, connected: 4, failing: 0 },
          agents: { total: 3, active: 2 },
        },
      }),
      queries: [],
    }),
  };
});

function renderPage(element: React.ReactElement) {
  return render(<MemoryRouter>{element}</MemoryRouter>);
}

afterEach(() => {
  cleanup();
  state.ownerCLevel = true;
  state.capabilities = ["*"];
  state.readModels = {};
  state.technology = null;
});

describe("CompanyCLevelSpacePage", () => {
  it("shows the company name and live numbers, with no decision form or goals", () => {
    renderPage(<CompanyCLevelSpacePage />);

    expect(screen.getByRole("heading", { level: 1, name: "Grupo Yatta" })).toBeInTheDocument();
    expect(screen.getByText("14")).toBeInTheDocument();
    expect(screen.getByText("2")).toBeInTheDocument();
    expect(screen.getByText("4 vendedores nas revendas")).toBeInTheDocument();
    expect(screen.queryByText(/franquia/i)).toBeNull();
    expect(screen.queryByText(/unidades ativas/i)).toBeNull();
    expect(screen.queryByText(/Registrar uma decisão/)).toBeNull();
    expect(screen.queryByText(/Metas do mês/)).toBeNull();
    expect(screen.queryByRole("button", { name: "Registrar" })).toBeNull();
  });

  it("links only to real company screens", () => {
    renderPage(<CompanyCLevelSpacePage />);
    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href"));
    expect(hrefs).toEqual(
      expect.arrayContaining(["/empresa/dados", "/gestao/equipe", "/admin/users"]),
    );
    for (const dead of [
      "/gestao/estrategia",
      "/governanca/contratos",
      "/pessoas",
      "/empresa",
      "/gestao/metas",
      "/gestao/bi",
      "/gestao/academy",
      "/academy",
    ]) {
      expect(hrefs).not.toContain(dead);
    }
  });

  it("hides destinations the runtime cannot open", () => {
    state.capabilities = ["executive.read"];
    renderPage(<CompanyCLevelSpacePage />);
    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href"));
    expect(hrefs).not.toContain("/admin/users");
    expect(hrefs).not.toContain("/gestao/equipe");
  });
});

describe("EvaSystemCLevelSpacePage", () => {
  it("summarises the system state and lists owner screens for the owner", () => {
    renderPage(<EvaSystemCLevelSpacePage />);

    expect(screen.getByText("2 de 3")).toBeInTheDocument();
    expect(screen.getByText("Operando")).toBeInTheDocument();
    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href"));
    // Hub do Sistema: Saúde, Integrações, Flow e Agentes, Chips e Manual e documentação (26/10).
    expect(hrefs).toEqual(
      expect.arrayContaining([
        "/sistema/saude",
        "/integracoes",
        "/fluxos",
        "/devices",
        "/sistema/manual",
      ]),
    );
    expect(hrefs).not.toContain("/logs");
    expect(hrefs).not.toContain("/documentacao");
    expect(hrefs).not.toContain("/warmup");
    // O Éden virou capítulo do Manual (26/10): sem link para /eden no hub.
    expect(hrefs).not.toContain("/eden");
    expect(hrefs).not.toContain("/integracoes/notion");
    expect(hrefs).not.toContain("/sistema");
    expect(hrefs).not.toContain("/ajuste-ia");
    expect(hrefs).not.toContain("/integracoes/mcp");
    expect(screen.queryByText(/Próximas fases/)).toBeNull();
    expect(screen.queryByRole("link", { name: /Ads/ })).toBeNull();
  });

  it("keeps owner-only screens out of the hub for executive operators", () => {
    state.ownerCLevel = false;
    renderPage(<EvaSystemCLevelSpacePage />);
    const hrefs = screen.getAllByRole("link").map((link) => link.getAttribute("href"));
    expect(hrefs).not.toContain("/integracoes");
    expect(hrefs).not.toContain("/agentes/orquestra");
    // Agent Factory foi escondida pelo dono (26/10).
    expect(hrefs).not.toContain("/agentes/factory");
    expect(hrefs).toContain("/devices");
  });

  it("flags attention points instead of claiming everything is fine", () => {
    state.technology = {
      enabled: true,
      isLoading: false,
      isError: false,
      data: {
        chips: { TOTAL: 3, ACTIVE: 1, AVAILABLE: 0, WARMING: 0, READY: 0, BLOCKED: 2 },
        devices: { total: 2, connected: 1, failing: 1 },
        agents: { total: 1, active: 1 },
      },
    };
    renderPage(<EvaSystemCLevelSpacePage />);
    expect(screen.getByText("Com pontos de atenção")).toBeInTheDocument();
    expect(screen.getByText("1 com falha")).toBeInTheDocument();
  });
});
