import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { ApiClient } from "@/lib/eva/api-manager";
import { ApiManagerPanel } from "@/components/eva/integrations/ApiManagerPanel";

const state = vi.hoisted(() => ({
  scopes: {
    data: [{ scope: "usage.read", product: "Base", label: "Ler consumo" }] as unknown,
    isError: false,
  },
  scopesRefetch: undefined as unknown as ReturnType<typeof vi.fn>,
  rotate: undefined as unknown as ReturnType<typeof vi.fn>,
  clients: { data: [] as unknown[], isLoading: false, isError: false, error: null as unknown },
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({ isLoading: false, data: { empresaId: "empresa-1" } }),
}));

vi.mock("@/lib/eva/api-manager", async (importOriginal) => {
  const original = await importOriginal<typeof import("@/lib/eva/api-manager")>();
  const mutation = { mutate: vi.fn(), isPending: false };
  return {
    ...original,
    useApiManager: () => ({
      clients: { ...state.clients, refetch: vi.fn() },
      scopes: { ...state.scopes, refetch: state.scopesRefetch },
      partners: {
        data: [
          { id: "p1", name: "Parceiro A", created_at: "2026-11-07T00:00:00Z", client_count: 1 },
        ],
      },
      createPartner: { mutateAsync: vi.fn(), isPending: false },
      create: mutation,
      authorize: mutation,
      revoke: mutation,
      rotate: { mutate: state.rotate, isPending: false },
    }),
  };
});

const client: ApiClient = {
  id: "1",
  partner_name: "Parceiro Teste",
  description: null,
  environment: "sandbox",
  client_id: "yat_test_abc",
  secret_last4: "9f3a",
  scopes: ["usage.read"],
  status: "pending",
  expired: false,
  expires_at: null,
  created_at: "2026-11-07T12:00:00Z",
  authorized_at: null,
  revoked_at: null,
  revoke_reason: null,
  secret_rotated_at: null,
};

describe("painel do Gestor de API", () => {
  afterEach(cleanup);

  beforeEach(() => {
    state.clients = { data: [], isLoading: false, isError: false, error: null };
    state.scopes = {
      data: [{ scope: "usage.read", product: "Base", label: "Ler consumo" }],
      isError: false,
    };
    state.scopesRefetch = vi.fn();
    state.rotate = vi.fn();
  });

  it("mostra o estado vazio com a próxima ação", () => {
    render(<ApiManagerPanel />);
    expect(screen.getByText("Nenhuma credencial ainda")).toBeInTheDocument();
  });

  it("oferece autorizar a credencial pendente, sem expor segredo", () => {
    state.clients.data = [client];
    const { container } = render(<ApiManagerPanel />);
    expect(screen.getAllByText("Parceiro Teste").length).toBeGreaterThan(0);
    expect(screen.getAllByRole("button", { name: "Autorizar" }).length).toBeGreaterThan(0);
    expect(container.textContent).not.toContain("secret_hash");
  });

  it("não oferece ação em credencial revogada", () => {
    state.clients.data = [{ ...client, status: "revoked" }];
    render(<ApiManagerPanel />);
    expect(screen.queryByRole("button", { name: "Autorizar" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Revogar" })).not.toBeInTheDocument();
  });

  it("traduz erro de acesso", () => {
    state.clients = {
      data: [],
      isLoading: false,
      isError: true,
      error: new Error("API-MANAGER-403"),
    };
    render(<ApiManagerPanel />);
    expect(
      screen.getByText(/Só a Diretoria pode gerenciar credenciais de API./),
    ).toBeInTheDocument();
  });

  it("dá tom ao selo por situação", () => {
    state.clients.data = [
      { ...client, id: "a", partner_name: "A", status: "authorized" },
      { ...client, id: "b", partner_name: "B", status: "revoked" },
      { ...client, id: "c", partner_name: "C", status: "authorized", expired: true },
      { ...client, id: "d", partner_name: "D", status: "pending" },
    ];
    render(<ApiManagerPanel />);
    const tone = (label: string) =>
      screen
        .getAllByText(label)
        .map((el) => el.closest("[class*='eva-tone-']")?.className ?? "")
        .join(" ");
    expect(tone("Autorizada")).toContain("eva-tone-success");
    expect(tone("Revogada")).toContain("eva-tone-danger");
    expect(tone("Vencida")).toContain("eva-tone-warning");
    expect(tone("Aguardando autorização")).toContain("eva-tone-warning");
  });

  it("o diálogo do segredo só fecha em Já guardei", async () => {
    state.clients.data = [{ ...client, status: "authorized" }];
    state.rotate.mockImplementation((_id, opts) =>
      opts.onSuccess({ ...client, client_id: "yat_test_abc", client_secret: "segredo-novo" }),
    );
    render(<ApiManagerPanel />);
    fireEvent.click(screen.getAllByRole("button", { name: "Trocar segredo" })[0]);
    const confirm = await screen.findAllByRole("button", { name: "Trocar segredo" });
    fireEvent.click(confirm[confirm.length - 1]);
    expect(await screen.findByText("Guarde o segredo agora")).toBeInTheDocument();
    fireEvent.keyDown(screen.getByRole("dialog"), { key: "Escape", code: "Escape" });
    expect(screen.getByText("Guarde o segredo agora")).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Já guardei" }));
    expect(screen.queryByText("Guarde o segredo agora")).not.toBeInTheDocument();
  });

  it("explica a falha das permissões e permite tentar de novo", () => {
    state.scopes = { data: undefined, isError: true };
    render(<ApiManagerPanel />);
    expect(screen.getByText(/Não foi possível carregar as permissões/)).toBeInTheDocument();
    expect(screen.getAllByRole("button", { name: "Gerar credencial" })[0]).toBeDisabled();
    fireEvent.click(screen.getByRole("button", { name: "Tentar novamente" }));
    expect(state.scopesRefetch).toHaveBeenCalled();
  });
});
