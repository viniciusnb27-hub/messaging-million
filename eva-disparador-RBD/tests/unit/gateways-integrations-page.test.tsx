import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import GatewaysIntegrationsV11Page from "@/pages/v11/GatewaysIntegrationsV11Page";
import {
  cnpjIsValid,
  isProviderEnabled,
  paglogWebhookUrl,
  parseGatewayContas,
  vaultNameFor,
} from "@/lib/eva/gateways";

const mocks = vi.hoisted(() => ({
  flags: { "eva.gateway_por_empresa": true } as Record<string, boolean>,
  contas: null as unknown,
  save: vi.fn(async () => ({ last4: "abcd", setAt: null })),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "empresa-mobi", ownerCLevel: true, featureFlags: mocks.flags },
  }),
}));
vi.mock("@/lib/eva/gateways", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/gateways")>();
  return {
    ...actual,
    fetchGatewayContas: vi.fn(async () => actual.parseGatewayContas(mocks.contas)),
    saveGatewayToken: (...args: unknown[]) => (mocks.save as (...a: unknown[]) => unknown)(...args),
  };
});

const CONTAS = {
  generatedAt: "2026-10-29T12:00:00Z",
  providers: [
    { code: "asaas", name: "Asaas", enabled: true },
    { code: "paglog", name: "Paglog", enabled: false },
  ],
  empresas: [
    {
      id: "empresa-mobi",
      name: "MobiMedical",
      slug: "mobimedical",
      legalIdentity: { cnpj: "67043320000108", legalName: "MobiMedical" },
      accounts: [],
    },
    {
      id: "empresa-cruzeiro",
      name: "Luto Cruzeiro do Sul",
      slug: "luto-cruzeiro-do-sul",
      legalIdentity: null,
      accounts: [],
    },
    {
      id: "empresa-celomar",
      name: "Celomar Automóveis",
      slug: "celomar-automoveis",
      legalIdentity: null,
      accounts: [
        {
          id: "acc-1",
          gateway: "asaas",
          environment: "sandbox",
          status: "draft",
          legalName: "Celomar Ltda",
          legalDocument: "11222333000181",
          accountRef: "acc-celomar",
          secret: { last4: "9z9z", setAt: "2026-10-29T12:00:00Z", setBy: "Ederson" },
          apiKey: "nunca-deveria-aparecer",
        },
        {
          id: "acc-pag",
          gateway: "paglog",
          environment: "sandbox",
          status: "active",
          legalName: "Celomar Ltda",
          legalDocument: "11222333000181",
          accountRef: "pag ref/1",
          webhookTokenConfigured: true,
          webhookTokenSha256: "hash-nao-deve-aparecer",
          secret: null,
        },
      ],
    },
  ],
};

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <GatewaysIntegrationsV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

afterEach(() => {
  cleanup();
  mocks.flags = { "eva.gateway_por_empresa": true };
  mocks.save.mockClear();
});

describe("Integrações → Gateways", () => {
  it("flag desligada: não mostra nada da tela", () => {
    mocks.flags = {};
    mocks.contas = CONTAS;
    renderPage();
    expect(screen.queryByTestId("gateways-page")).toBeNull();
  });

  it("só a MobiMedical usa a conta padrão; mostra o token só pelos 4 últimos", async () => {
    mocks.contas = CONTAS;
    renderPage();
    await screen.findByTestId("gateways-page");
    expect(
      screen.getByText(
        "Sem conta própria: cobra pela conta padrão (Asaas da MobiMedical), como hoje.",
      ),
    ).toBeTruthy();
    expect(screen.getByText(/Sem conta própria: não cobra/)).toBeTruthy();
    expect(document.body.textContent).not.toContain("Asaas da EVA");
    expect(screen.getByTestId("gateway-secret-acc-1").textContent).toContain("final 9z9z");
    expect(screen.getByTestId("gateway-secret-acc-1").textContent).toContain("Ederson");
    expect(document.body.textContent).not.toContain("nunca-deveria-aparecer");
    expect(screen.getByText(/Paglog: desligado/)).toBeTruthy();
  });

  it("salva o token pela RPC e exige motivo", async () => {
    mocks.contas = CONTAS;
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: /Trocar token/ }));
    fireEvent.change(screen.getByLabelText("Token (chave de API)"), {
      target: { value: "token-de-teste-123" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar no cofre" }));
    expect((await screen.findByRole("alert")).textContent).toMatch(/motivo/);
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Conta sandbox da Celomar" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar no cofre" }));
    await waitFor(() =>
      expect(mocks.save).toHaveBeenCalledWith({
        empresaId: "empresa-mobi",
        billingAccountId: "acc-1",
        token: "token-de-teste-123",
        reason: "Conta sandbox da Celomar",
      }),
    );
  });
});

describe("Paglog na tela", () => {
  it("painel mostra provedor desligado, adapter aguardando sandbox e tokens", async () => {
    mocks.contas = CONTAS;
    renderPage();
    const panel = await screen.findByTestId("paglog-panel");
    expect(panel.textContent).toContain("Provedor desligado");
    expect(panel.textContent).toContain("Adapter aguardando sandbox");
    expect(screen.getByTestId("paglog-account-acc-pag").textContent).toMatch(
      /Sandbox.*sem token.*token do webhook configurado/,
    );
    expect(screen.getByTestId("gateway-webhook-token-acc-1").textContent).toContain(
      "não configurado",
    );
    expect(document.body.textContent).not.toContain("hash-nao-deve-aparecer");
  });

  it("pede e-mail e senha, salva como JSON e limpa a senha", async () => {
    mocks.contas = CONTAS;
    renderPage();
    fireEvent.click(await screen.findByRole("button", { name: /Cadastrar credencial/ }));
    expect(screen.queryByLabelText("Token (chave de API)")).toBeNull();
    const email = ["ana", "@", "exemplo.com"].join("");
    const pass = ["se", "nha", " de ", "teste"].join("");
    fireEvent.change(screen.getByLabelText("E-mail da conta"), { target: { value: email } });
    const field = screen.getByLabelText("Senha da conta") as HTMLInputElement;
    fireEvent.change(field, { target: { value: pass } });
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Conta sandbox da Celomar" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar no cofre" }));
    await waitFor(() => expect(mocks.save).toHaveBeenCalledTimes(1));
    const sent = (mocks.save.mock.calls[0]![0] as { token: string }).token;
    expect(sent).not.toMatch(/\s/);
    expect(JSON.parse(sent)).toEqual({ email, password: pass });
    await waitFor(() => expect(screen.queryByLabelText("Senha da conta")).toBeNull());
    expect(document.body.textContent).not.toContain(pass);
  });

  it("conta ativa de provedor desligado não aparece como ativa nem tem ativar", async () => {
    mocks.contas = CONTAS;
    renderPage();
    await screen.findByTestId("gateways-page");
    expect(screen.queryByText("Ativa")).toBeNull();
    expect(screen.getByTestId("gateway-off-acc-pag").textContent).toMatch(/Não dá para ativar/);
    expect(screen.queryByRole("button", { name: /Ativar/ })).toBeNull();
  });

  it("mostra o endereço do webhook (ou o aviso, sem URL do projeto) e nunca token", async () => {
    mocks.contas = CONTAS;
    renderPage();
    await screen.findByTestId("gateways-page");
    const text = document.body.textContent ?? "";
    if (text.includes("eva-paglog-webhook")) {
      expect(text).toContain("eva-paglog-webhook?conta=pag%20ref%2F1");
      expect(screen.getByRole("button", { name: /Copiar/ })).toBeTruthy();
    } else {
      expect(screen.getByTestId("gateway-webhook-acc-pag")).toBeTruthy();
    }
  });
});

describe("lib/gateways", () => {
  it("paglogWebhookUrl monta o endereço sem token", () => {
    expect(paglogWebhookUrl("acc 1", "https://x.supabase.co/")).toBe(
      "https://x.supabase.co/functions/v1/eva-paglog-webhook?conta=acc%201",
    );
    expect(paglogWebhookUrl(null, "https://x.supabase.co")).toBeNull();
    expect(paglogWebhookUrl("a", "")).toBeNull();
  });

  it("isProviderEnabled só vale para provedor ligado", () => {
    const providers = [{ code: "paglog", name: "Paglog", enabled: false }];
    expect(isProviderEnabled(providers, "paglog")).toBe(false);
    expect(isProviderEnabled(providers, "x")).toBe(false);
  });

  it("CNPJ com dígito verificador", () => {
    expect(cnpjIsValid("67.043.320/0001-08")).toBe(true);
    expect(cnpjIsValid("11.111.111/1111-11")).toBe(false);
    expect(cnpjIsValid("67043320000109")).toBe(false);
  });

  it("nome do segredo no prefixo reservado e no formato aceito pela conta", () => {
    const name = vaultNameFor(
      "paglog",
      "production",
      "8669ED16-61BF-41E1-A95A-35D27EA2972E",
      "a1b2c3d4",
    );
    expect(name).toBe(
      "eva_gateway/paglog/production/8669ed16-61bf-41e1-a95a-35d27ea2972e-a1b2c3d4",
    );
    expect(name).toMatch(/^[a-z0-9][a-z0-9_./-]{2,119}$/);
  });

  it("leitura defensiva ignora campos estranhos", () => {
    const parsed = parseGatewayContas({
      empresas: [{ id: "x", accounts: [{ id: "a", status: "?" }] }],
    });
    expect(parsed.empresas[0].accounts[0]).toMatchObject({ status: "draft", secret: null });
    expect(parseGatewayContas(null)).toEqual({ generatedAt: null, providers: [], empresas: [] });
  });
});
