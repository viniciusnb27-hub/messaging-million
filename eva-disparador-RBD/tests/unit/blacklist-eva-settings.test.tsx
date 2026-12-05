import { readFileSync } from "node:fs";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter, Route, Routes } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import {
  ALL_PRODUCTS_LABEL,
  isMissingRpc,
  isReasonValid,
  maskPhone,
  parseBlacklistOverview,
  productLabel,
} from "@/lib/eva/blacklist-eva";
import SettingsPage, { passwordProblem } from "@/pages/SettingsPage";
import BlacklistEvaV11Page from "@/pages/v11/BlacklistEvaV11Page";

const state = vi.hoisted(() => ({
  runtime: { isLoading: false, data: null as unknown },
  list: vi.fn(),
  remove: vi.fn(),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({ useEvaV11Runtime: () => state.runtime }));
vi.mock("@/lib/eva/blacklist-eva", async (importOriginal) => {
  const original = await importOriginal<typeof import("@/lib/eva/blacklist-eva")>();
  return { ...original, fetchBlacklist: state.list, removeFromBlacklist: state.remove };
});
vi.mock("@/hooks/useAuth", () => ({ useAuth: () => ({ user: { id: "u", email: "a@b.com" } }) }));
vi.mock("@/hooks/useUserRole", () => ({ useUserRole: () => ({ isCLevel: false }) }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: {
    from: () => ({
      select: () => ({ eq: () => ({ single: async () => ({ data: { name: "Ana" } }) }) }),
    }),
    auth: { updateUser: vi.fn() },
  },
}));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

const overview = {
  items: [
    {
      id: "1",
      phone: "5511999990001",
      product_code: null,
      reason: "Pediu para sair",
      removable: false,
      created_at: "2026-10-01T00:00:00Z",
    },
    {
      id: "2",
      phone: "5511999990002",
      product_code: "MOBIMEDICAL",
      reason: "Manual",
      removable: true,
    },
  ],
  products: [{ code: "MOBIMEDICAL", name: "MobiMedical" }],
};

function setRuntime(owner: boolean, flag: boolean) {
  state.runtime = {
    isLoading: false,
    data: {
      empresaId: "e1",
      ownerCLevel: owner,
      featureFlags: { "eva.blacklist_eva": flag },
      capabilities: [],
      roles: [],
    },
  };
}

describe("lista e contrato", () => {
  it("registro antigo sem produto aparece como Todos os produtos", () => {
    const parsed = parseBlacklistOverview(overview);
    expect(parsed.items).toHaveLength(2);
    expect(productLabel(parsed.items[0].productCode, parsed.products)).toBe(ALL_PRODUCTS_LABEL);
    expect(productLabel("MOBIMEDICAL", parsed.products)).toBe("MobiMedical");
    expect(parsed.items[1].removable).toBe(true);
  });
  it("mascara o número e exige motivo", () => {
    expect(maskPhone("5511999990001")).not.toContain("9999");
    expect(isReasonValid("ab")).toBe(false);
    expect(isReasonValid("pediu por telefone")).toBe(true);
  });
  it("reconhece RPC ainda não publicada", () => {
    expect(isMissingRpc({ code: "PGRST202" })).toBe(true);
    expect(isMissingRpc({ code: "42501" })).toBe(false);
  });
});

describe("tela Blacklist da EVA", () => {
  beforeEach(() => {
    state.list.mockReset();
    state.list.mockResolvedValue(parseBlacklistOverview(overview));
    state.remove.mockReset();
    state.remove.mockResolvedValue(undefined);
  });
  afterEach(() => cleanup());

  it("quem não é da Diretoria vê acesso restrito e nada é lido", () => {
    setRuntime(false, true);
    render(
      <MemoryRouter>
        <BlacklistEvaV11Page />
      </MemoryRouter>,
    );
    expect(screen.getByText("Acesso restrito à Diretoria")).toBeTruthy();
    expect(state.list).not.toHaveBeenCalled();
  });

  it("com a flag desligada não abre a lista", () => {
    setRuntime(true, false);
    render(
      <MemoryRouter>
        <BlacklistEvaV11Page />
      </MemoryRouter>,
    );
    expect(screen.getByText("Blacklist da EVA ainda não liberada")).toBeTruthy();
    expect(state.list).not.toHaveBeenCalled();
  });

  it("pedido do contato não tem Liberar e liberar pede motivo", async () => {
    setRuntime(true, true);
    render(
      <MemoryRouter>
        <BlacklistEvaV11Page />
      </MemoryRouter>,
    );
    await waitFor(() => expect(screen.getAllByText("Pedido do contato").length).toBeGreaterThan(0));
    expect(screen.getAllByText("Liberar")).toHaveLength(2);
    fireEvent.click(screen.getAllByText("Liberar")[0]);
    const confirm = await screen.findByText("Sim, liberar");
    expect((confirm as HTMLButtonElement).disabled).toBe(true);
    fireEvent.change(screen.getByLabelText("Motivo da liberação"), {
      target: { value: "voltou a pedir contato" },
    });
    fireEvent.click(confirm);
    await waitFor(() =>
      expect(state.remove).toHaveBeenCalledWith("e1", "2", "voltou a pedir contato"),
    );
  });
});

describe("Perfil", () => {
  afterEach(() => cleanup());
  it("só tem nome, e-mail e troca de senha, sem Plano nem Blacklist", () => {
    render(
      <MemoryRouter initialEntries={["/settings"]}>
        <SettingsPage />
      </MemoryRouter>,
    );
    expect(screen.queryByText("Plano")).toBeNull();
    expect(screen.queryByText("Blacklist")).toBeNull();
    expect(screen.getAllByText("Trocar senha").length).toBeGreaterThan(0);
  });
  it("rota antiga ?aba=blacklist leva ao novo lugar", () => {
    render(
      <MemoryRouter initialEntries={["/settings?aba=blacklist"]}>
        <Routes>
          <Route path="/settings" element={<SettingsPage />} />
          <Route path="/sistema/blacklist" element={<p>nova</p>} />
        </Routes>
      </MemoryRouter>,
    );
    expect(screen.getByText("nova")).toBeTruthy();
  });
  it("valida a senha", () => {
    expect(passwordProblem("curta", "curta")).toContain("pelo menos");
    expect(passwordProblem("senhalonga1", "outra")).toContain("confirmação");
    expect(passwordProblem("senhalonga1", "senhalonga1")).toBeNull();
  });
});

describe("contrato do código", () => {
  it("o menu da Diretoria lista a Blacklist ao lado de Chips e o selo está na ficha", () => {
    const spaces = readFileSync("src/lib/eva/c-level-spaces.ts", "utf8");
    expect(spaces.indexOf("Blacklist da EVA")).toBeLessThan(spaces.indexOf('label: "Chips"'));
    expect(readFileSync("src/pages/v11/Customer360V11Page.tsx", "utf8")).toContain(
      "<BlacklistBadge",
    );
  });
});
