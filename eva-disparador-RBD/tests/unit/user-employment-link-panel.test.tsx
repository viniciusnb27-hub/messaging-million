import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const rawRpc = vi.fn();
vi.mock("@/integrations/supabase/rpc", () => ({ rawRpc: (...a: unknown[]) => rawRpc(...a) }));
vi.mock("sonner", () => ({ toast: { error: vi.fn(), success: vi.fn() } }));

import { UserEmploymentLinkPanel } from "@/components/eva/users/UserEmploymentLinkPanel";

const baseUser = {
  userId: "u1",
  name: "Ana",
  email: "ana@x.com",
  role: "seller",
  active: true,
  hasSellerProfile: true,
  sellerActive: true,
  workMode: "internal",
  fieldEnabled: false,
  commissionEmploymentType: null,
  employment: null,
};

function setup(canEdit: boolean, userOver: Record<string, unknown> = {}) {
  rawRpc.mockImplementation(async (name: string) => {
    if (name === "eva_user_work_profile_list") {
      return {
        data: { empresaId: "e1", canEdit, users: [{ ...baseUser, ...userOver }] },
        error: null,
      };
    }
    return { data: { status: "updated" }, error: null };
  });
  return render(<UserEmploymentLinkPanel empresaId="e1" roleLabel={(r) => r} />);
}

describe("UserEmploymentLinkPanel", () => {
  beforeEach(() => rawRpc.mockReset());
  afterEach(() => cleanup());

  it("canEdit false: controles desabilitados e aviso", async () => {
    setup(false);
    await screen.findByText("Ana");
    expect(screen.getByRole("switch")).toBeDisabled();
    expect(screen.getByLabelText("Vínculo")).toBeDisabled();
    expect(screen.getByRole("button", { name: "Salvar vínculo" })).toBeDisabled();
    expect(screen.getByText("Só a Diretoria altera")).toBeTruthy();
  });

  it("sem perfil de vendedor: interruptor liberado, com explicação de que o perfil é criado", async () => {
    setup(true, { hasSellerProfile: false, workMode: null });
    await screen.findByText("Ana");
    expect(screen.getByRole("switch")).not.toBeDisabled();
    expect(screen.getByText(/Sem perfil de vendedor/)).toBeTruthy();
  });

  it("perfil sem unidade de negócio: mostra o aviso de comissão pendente", async () => {
    setup(true, { businessUnitMissing: true });
    await screen.findByText("Ana");
    expect(screen.getByText("comissão pendente: definir unidade")).toBeTruthy();
  });

  it("liga PAP pela RPC certa", async () => {
    setup(true);
    await screen.findByText("Ana");
    fireEvent.click(screen.getByRole("switch"));
    await waitFor(() =>
      expect(rawRpc).toHaveBeenCalledWith("eva_user_field_mode_set", {
        p_empresa_id: "e1",
        p_user_id: "u1",
        p_enabled: true,
      }),
    );
  });

  it("salva o vínculo PJ com CNPJ só em dígitos", async () => {
    setup(true);
    await screen.findByText("Ana");
    fireEvent.change(screen.getByLabelText("Vínculo"), { target: { value: "PJ" } });
    fireEvent.change(screen.getByLabelText("Início"), { target: { value: "2026-02-01" } });
    fireEvent.change(screen.getByLabelText("CNPJ (opcional)"), {
      target: { value: "11222333000181" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar vínculo" }));
    await waitFor(() =>
      expect(rawRpc).toHaveBeenCalledWith("eva_user_employment_set", {
        p_empresa_id: "e1",
        p_user_id: "u1",
        p_employment_type: "PJ",
        p_started_at: "2026-02-01",
        p_cnpj: "11222333000181",
      }),
    );
  });

  it("mostra aviso de divergência da comissão", async () => {
    setup(true, {
      commissionEmploymentType: "CLT",
      employment: { type: "PJ", startedAt: "2026-01-02", cnpj: null },
    });
    const note = await screen.findByTestId("commission-divergence");
    expect(note.textContent).toContain("Comissão usa CLT");
  });
});
