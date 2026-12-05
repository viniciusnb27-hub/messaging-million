import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ClinicDegustacaoSettingsCard } from "@/components/eva/ClinicDegustacaoSettingsCard";
import {
  DEGUSTACAO_PADRAO,
  degustacaoModeText,
  parseDegustacaoSettings,
  setDegustacaoSettings,
} from "@/lib/eva/clinic-degustacao";

// Decisão do dono de 26/10, item 1: degustação padrão é "1 consulta".

const mocks = vi.hoisted(() => ({ rpc: vi.fn() }));
vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: mocks.rpc } }));

const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20261026750000_eva_degustacao_padrao_consulta.sql"),
  "utf8",
);
const answer = (settings: Record<string, unknown>, extra: Record<string, unknown> = {}) => ({
  allowed: true,
  enabled: true,
  settings: {
    kind: "CONSULTA",
    consultations: 1,
    days: 7,
    consultaValidDays: 30,
    configured: false,
    ...settings,
  },
  ...extra,
});

function renderCard() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <ClinicDegustacaoSettingsCard empresaId="e1" />
    </QueryClientProvider>,
  );
}

beforeEach(() => mocks.rpc.mockReset());
afterEach(() => cleanup());

describe("degustação: padrão 1 consulta", () => {
  it("o padrão é CONSULTA e modo ausente ou desconhecido vira CONSULTA", () => {
    expect(DEGUSTACAO_PADRAO).toBe("CONSULTA");
    expect(parseDegustacaoSettings(answer({}))?.kind).toBe("CONSULTA");
    expect(parseDegustacaoSettings(answer({ kind: undefined }))?.kind).toBe("CONSULTA");
    expect(parseDegustacaoSettings(answer({ kind: "SEMANA" }))?.kind).toBe("CONSULTA");
    expect(parseDegustacaoSettings(answer({ kind: "DIAS" }))?.kind).toBe("DIAS");
    expect(parseDegustacaoSettings({ allowed: false })).toBeNull();
  });

  it("explica o modo em PT-BR", () => {
    expect(
      degustacaoModeText({ kind: "CONSULTA", consultations: 1, days: 7, consultaValidDays: 30 }),
    ).toBe("1 consulta grátis (vale 30 dias para ser usada)");
    expect(
      degustacaoModeText({ kind: "DIAS", consultations: 1, days: 7, consultaValidDays: 30 }),
    ).toBe("7 dias de acesso a partir da ativação do portal");
  });

  it("a tela da Diretoria mostra 1 consulta como padrão e salva com motivo", async () => {
    mocks.rpc.mockImplementation(async (name: string) =>
      name === "eva_clinic_degustacao_settings"
        ? { data: answer({}), error: null }
        : { data: answer({ configured: true }), error: null },
    );
    renderCard();
    expect(await screen.findByText(/1 consulta grátis/)).toBeTruthy();
    expect(screen.getByText(/Em vigor: .*\(padrão\)/)).toBeTruthy();
    expect(
      screen.getByRole("radio", { name: "1 consulta (padrão)" }).getAttribute("aria-checked"),
    ).toBe("true");
    fireEvent.change(screen.getByLabelText("Motivo da mudança da degustação"), {
      target: { value: "Decisão do dono" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar" }));
    await waitFor(() =>
      expect(mocks.rpc).toHaveBeenCalledWith("eva_clinic_degustacao_settings_set", {
        p_empresa: "e1",
        p_kind: "CONSULTA",
        p_days: 7,
        p_reason: "Decisão do dono",
      }),
    );
    expect(await screen.findByText(/Vale para as próximas/)).toBeTruthy();
  });

  it("some para quem não é Diretoria", async () => {
    mocks.rpc.mockResolvedValue({ data: { allowed: false }, error: null });
    const { container } = renderCard();
    await waitFor(() => expect(mocks.rpc).toHaveBeenCalled());
    expect(container.textContent).toBe("");
  });

  it("repassa o erro do banco", async () => {
    mocks.rpc.mockResolvedValue({ data: null, error: { message: "clinic_degustacao_disabled" } });
    await expect(setDegustacaoSettings("e1", "CONSULTA", 7, "Motivo")).rejects.toThrow(
      "clinic_degustacao_disabled",
    );
  });
});

describe("migration 20261026750000", () => {
  it("fixa CONSULTA/1 e não toca nas degustações em andamento", () => {
    expect(migration).toMatch(/alter column kind set default 'CONSULTA'/);
    expect(migration).toMatch(/set kind='CONSULTA', consultations=1/);
    expect(migration).not.toMatch(/update private\.eva_clinic_degustacoes\b/);
    expect(migration).not.toMatch(/insert into public\.eva_finance_/);
  });
});
