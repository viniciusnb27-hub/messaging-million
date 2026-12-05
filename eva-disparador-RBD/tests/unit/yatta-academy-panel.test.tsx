import { cleanup, render, screen } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import { YattaAcademyPanel } from "@/components/eva/YattaAcademyPanel";
import {
  YATTA_ACADEMY_SSO_ACTION,
  groupYattaAcademyProgress,
  openYattaAcademy,
  type YattaAcademyProgressRow,
} from "@/lib/eva/yatta-academy";

const mocks = vi.hoisted(() => ({ rpc: vi.fn(), invoke: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: mocks.rpc, functions: { invoke: mocks.invoke } },
}));

function row(overrides: Partial<YattaAcademyProgressRow>): YattaAcademyProgressRow {
  return {
    seller_user_id: "seller-a",
    seller_name: "Ana",
    trilha: "MOBIMEDICAL",
    enrolled: true,
    modules_total: 2,
    modules_completed: 1,
    lessons_completed: 2,
    last_activity_at: "2026-10-23T12:00:00Z",
    score_total: 72,
    current_level: 2,
    approved: false,
    certified_at: null,
    ...overrides,
  };
}

function renderPanel(mode: "self" | "team") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <YattaAcademyPanel empresaId="empresa-1" mode={mode} />
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.rpc.mockReset();
  mocks.invoke.mockReset();
  document.body.innerHTML = "";
});

describe("Academy na EVA", () => {
  it("agrupa as trilhas por vendedor e ignora trilha sem módulo", () => {
    const sellers = groupYattaAcademyProgress([
      row({}),
      row({ trilha: "GERAL", modules_total: 0, modules_completed: 0, last_activity_at: null }),
      row({ seller_user_id: "seller-b", seller_name: null, enrolled: false, score_total: null }),
    ]);
    expect(sellers).toHaveLength(2);
    expect(sellers[0]).toMatchObject({
      name: "Ana",
      trilhas: [{ trilha: "MOBIMEDICAL", completed: 1, total: 2 }],
      lastActivityAt: "2026-10-23T12:00:00Z",
    });
    expect(sellers[1]).toMatchObject({ name: "Sem nome", enrolled: false });
  });

  it("mostra o progresso da equipe pela RPC eva_academy_team_progress", async () => {
    mocks.rpc.mockResolvedValue({ data: [row({ approved: true })], error: null });
    renderPanel("team");
    expect(await screen.findByText("Ana")).toBeTruthy();
    expect(screen.getByText("Aprovado")).toBeTruthy();
    expect(screen.getByText(/MobiMedical: 1\/2/)).toBeTruthy();
    expect(mocks.rpc).toHaveBeenCalledWith("eva_academy_team_progress", {
      p_empresa_id: "empresa-1",
    });
  });

  it("não mostra o botão Abrir Academy (app externo desativado)", async () => {
    mocks.rpc.mockResolvedValue({ data: [], error: null });
    renderPanel("self");
    expect(await screen.findByText(/Ninguém da equipe/)).toBeTruthy();
    expect(screen.queryByRole("button", { name: /Abrir Academy/ })).toBeNull();
  });

  it("envia o assertion por POST para o endereço fixo, nunca na URL", async () => {
    mocks.invoke.mockResolvedValue({
      data: { action: YATTA_ACADEMY_SSO_ACTION, assertion: "a.b.c" },
      error: null,
    });
    const submit = vi
      .spyOn(HTMLFormElement.prototype, "submit")
      .mockImplementation(() => undefined);
    await openYattaAcademy("empresa-1");
    const form = document.querySelector("form")!;
    expect(form.method).toBe("post");
    expect(form.action).toBe(YATTA_ACADEMY_SSO_ACTION);
    expect((form.querySelector("input[name=assertion]") as HTMLInputElement).value).toBe("a.b.c");
    expect(submit).toHaveBeenCalledOnce();
    expect(mocks.invoke).toHaveBeenCalledWith("academy-sso-handoff", {
      body: { empresaId: "empresa-1" },
    });
    submit.mockRestore();
  });

  it("recusa um destino diferente do Academy", async () => {
    mocks.invoke.mockResolvedValue({
      data: { action: "https://evil.example/auth/sso", assertion: "a.b.c" },
      error: null,
    });
    await expect(openYattaAcademy("empresa-1")).rejects.toThrow("yatta_academy_sso_unavailable");
    expect(document.querySelector("form")).toBeNull();
  });
});
