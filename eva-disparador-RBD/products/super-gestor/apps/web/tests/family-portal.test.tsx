// @vitest-environment jsdom
import { act } from "react";
import { createRoot, type Root } from "react-dom/client";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

/**
 * L32 — portal do cliente real (lado da família).
 *
 * Dados fictícios. Quem confere sessão, empresa e família é o banco
 * (supabase/tests/112_luto_portal.test.sql); aqui ficam a leitura da resposta,
 * os textos, a escolha entre demonstração e portal real e o fluxo da tela.
 */

const runtime = vi.hoisted(() => ({
  modules: [] as string[],
}));

vi.mock("../src/config/TenantRuntime", () => ({
  useTenantRuntime: () => ({
    tenant: {
      slug: "tenant-teste",
      branding: { shortName: "Plano Teste" },
      publicPaymentPortal: { tokenMinutes: 15 },
    },
    modules: runtime.modules,
    loading: false,
    hasModule: (code: string) => runtime.modules.includes(code),
  }),
}));

vi.mock("../src/auth/AuthProvider", () => ({
  useAuth: () => ({ user: null, loading: false, session: null, signOut: async () => undefined }),
}));

const { PortalPage, FamilyPortalPage } = await import("../src/pages/PortalPage");
const portal = await import("../src/data/family-portal");
const { PortalError } = await import("../src/components/second-copy/portal-client");
const { env } = await import("../src/lib/env");

(globalThis as { IS_REACT_ACT_ENVIRONMENT?: boolean }).IS_REACT_ACT_ENVIRONMENT = true;

const PLAN_MODULES = [
  "funeral_assistance",
  "telemedicine",
  "public_payment_portal",
  "client_portal",
];
const VEHICLE_MODULES = ["vehicle_sales", "vehicle_rentals", "billing", "public_payment_portal"];
// CPF fictício com dígitos verificadores válidos (usado em exemplos públicos).
const FAKE_CPF = "52998224725";

const RAW_OVERVIEW = {
  family: { name: "Família Exemplo", holderName: "Titular Exemplo" },
  plans: [
    {
      subscriptionId: "sub-1",
      productCode: "FUNERAL",
      productName: "Plano Exemplo Família",
      versionName: "Versão 1",
      status: "ACTIVE",
      startsAt: "2026-06-01",
      waitingPeriodEndsAt: "2026-11-30",
      inWaitingPeriod: true,
      recurringAmountCents: 0,
      billingDay: 10,
      contract: {
        id: "contrato-1",
        number: "CTR-EXEMPLO-1",
        status: "ACTIVE",
        signedAt: "2026-06-01T12:00:00Z",
        hasDocument: true,
      },
      benefits: [
        {
          code: "FUNERAL_SERVICE",
          name: "Assistência funeral",
          included: true,
          status: "ACTIVE",
          waitingPeriodEndsAt: "2026-07-01",
          inWaitingPeriod: false,
        },
        {
          code: "TRANSFER",
          name: "Translado",
          included: true,
          status: "ACTIVE",
          waitingPeriodEndsAt: "2026-11-30",
          inWaitingPeriod: true,
        },
      ],
    },
  ],
  people: [
    {
      personId: "p-1",
      name: "Titular Exemplo",
      relationship: "TITULAR",
      isHolder: true,
      coverages: [
        {
          subscriptionId: "sub-1",
          productCode: "FUNERAL",
          status: "ACTIVE",
          waitingPeriodEndsAt: "2026-07-01",
          inWaitingPeriod: false,
        },
      ],
    },
    {
      personId: "p-2",
      name: "Dependente Exemplo",
      relationship: "FILHO",
      isHolder: false,
      coverages: [
        {
          subscriptionId: "sub-1",
          productCode: "FUNERAL",
          status: "WAITING_CARENCY",
          waitingPeriodEndsAt: "2026-11-30",
          inWaitingPeriod: true,
        },
      ],
    },
  ],
  installments: [
    {
      id: "fat-1",
      source: "INVOICE",
      description: "Fatura 1",
      dueDate: "2026-08-10",
      amountCents: 5000,
      paidCents: 5000,
      balanceCents: 0,
      status: "PAID",
    },
    {
      id: "fat-2",
      source: "INVOICE",
      description: "Fatura 2",
      dueDate: "2026-09-10",
      amountCents: 5000,
      paidCents: 0,
      balanceCents: 5000,
      status: "OVERDUE",
    },
  ],
  telemedicine: [
    { memberId: "m-1", personName: "Titular Exemplo", status: "ACTIVE", accessAvailable: true },
  ],
  today: "2026-10-18",
  sessionExpiresAt: "2026-10-18T12:15:00Z",
};

// ---------------------------------------------------------------------------
// Módulo de dados
// ---------------------------------------------------------------------------

describe("portal da família: leitura da resposta", () => {
  it("lê plano, benefícios, pessoas, mensalidades e telemedicina", () => {
    const data = portal.normalizeFamilyPortal(RAW_OVERVIEW);
    expect(data.family).toEqual({ name: "Família Exemplo", holderName: "Titular Exemplo" });
    expect(data.plans).toHaveLength(1);
    expect(data.plans[0]?.contract?.hasDocument).toBe(true);
    expect(data.plans[0]?.benefits.map((benefit) => benefit.inWaitingPeriod)).toEqual([
      false,
      true,
    ]);
    expect(data.people.map((person) => person.isHolder)).toEqual([true, false]);
    expect(data.installments.map((item) => item.balanceCents)).toEqual([0, 5000]);
    expect(data.telemedicine[0]?.accessAvailable).toBe(true);
  });

  it("resposta vazia ou estranha não quebra a tela", () => {
    const data = portal.normalizeFamilyPortal({ plans: "x", people: [null], installments: [{}] });
    expect(data.family.name).toBe("Sua família");
    expect(data.plans).toEqual([]);
    expect(data.people[0]?.name).toBe("Pessoa");
    expect(data.installments[0]?.amountCents).toBe(0);
    expect(portal.normalizeFamilyPortal(null).telemedicine).toEqual([]);
  });

  it("um plano sem contrato fica sem contrato", () => {
    const data = portal.normalizeFamilyPortal({ plans: [{ subscriptionId: "s", contract: {} }] });
    expect(data.plans[0]?.contract).toBeNull();
  });
});

describe("portal da família: textos simples", () => {
  it("carência em palavras simples", () => {
    expect(portal.waitingPeriodText("2026-11-30", true)).toBe("Em carência até 30/11/2026");
    expect(portal.waitingPeriodText("2026-07-01", false)).toBe("Liberado desde 01/07/2026");
    expect(portal.waitingPeriodText(null, false)).toBe("Sem carência");
  });

  it("data sem mudar o dia por causa do fuso", () => {
    expect(portal.formatDate("2026-01-01")).toBe("01/01/2026");
    expect(portal.formatDate("2026-01-01T00:30:00Z")).toBe("01/01/2026");
    expect(portal.formatDate(null)).toBe("—");
  });

  it("situações em português, sem código técnico", () => {
    expect(portal.planStatusLabel("ACTIVE").text).toBe("Ativo");
    expect(portal.planStatusLabel("PENDING_SIGNATURE").text).toBe("Aguardando assinatura");
    expect(portal.installmentStatusLabel("OVERDUE")).toEqual({ text: "Vencida", tone: "danger" });
    expect(portal.memberStatusLabel("WAITING_CARENCY").text).toBe("Em carência");
    expect(portal.telemedicineStatusLabel("PENDING").text).toBe("Em preparação");
    expect(portal.planStatusLabel("ALGO_NOVO").text).toBe("Em atualização");
  });

  it("parentesco do titular e dos dependentes", () => {
    expect(portal.relationshipLabel("FILHO", false)).toBe("Filho(a)");
    expect(portal.relationshipLabel("Cônjuge", false)).toBe("Cônjuge");
    expect(portal.relationshipLabel("qualquer", true)).toBe("Titular");
    expect(portal.relationshipLabel(null, false)).toBe("Dependente");
  });

  it("separa mensalidades em aberto e pagas", () => {
    const { open, paid } = portal.splitInstallments(
      portal.normalizeFamilyPortal(RAW_OVERVIEW).installments,
    );
    expect(open.map((item) => item.id)).toEqual(["fat-2"]);
    expect(paid.map((item) => item.id)).toEqual(["fat-1"]);
  });
});

describe("portal da família: regra do dono", () => {
  it("portal real só para quem vende planos", () => {
    const has = (modules: string[]) => (code: string) => modules.includes(code);
    expect(portal.isFamilyPortalTenant(has(["funeral_assistance"]))).toBe(true);
    expect(portal.isFamilyPortalTenant(has(["telemedicine"]))).toBe(true);
    expect(portal.isFamilyPortalTenant(has(VEHICLE_MODULES))).toBe(false);
    expect(portal.isFamilyPortalTenant(has([]))).toBe(false);
  });
});

describe("portal da família: chamadas ao servidor", () => {
  function fakeInvoke(responses: Record<string, unknown>) {
    const calls: Array<Record<string, unknown>> = [];
    const invoke = vi.fn(async (name: string, options: { body: Record<string, unknown> }) => {
      calls.push({ name, ...options.body });
      const action = String(options.body.action);
      const response = responses[action];
      if (response instanceof Error) return { data: null, error: response };
      return { data: response, error: null };
    });
    return { invoke, calls };
  }

  it("usa o mesmo pedido de código e a mesma verificação da segunda via", async () => {
    const { invoke, calls } = fakeInvoke({
      request: { challengeId: "desafio-1", destinationMasked: "(41) *****-0000" },
      verify: { token: "token-1", expiresAt: "2026-10-18T12:15:00Z", receivables: [] },
    });
    const api = portal.createFamilyPortalApi(invoke, "tenant-teste");
    expect(await api.requestCode(FAKE_CPF)).toEqual({
      challengeId: "desafio-1",
      destinationMasked: "(41) *****-0000",
    });
    expect(await api.verifyCode("desafio-1", "123456", 15)).toEqual({
      token: "token-1",
      expiresAt: Date.parse("2026-10-18T12:15:00Z"),
    });
    expect(calls).toEqual([
      {
        name: "gestor-public-payment-portal",
        action: "request",
        tenantSlug: "tenant-teste",
        identifier: FAKE_CPF,
      },
      {
        name: "gestor-public-payment-portal",
        action: "verify",
        challengeId: "desafio-1",
        otp: "123456",
      },
    ]);
  });

  it("sem cadastro, não diz se o CPF existe", async () => {
    const { invoke } = fakeInvoke({ request: { accepted: true } });
    const api = portal.createFamilyPortalApi(invoke, "tenant-teste");
    expect((await api.requestCode(FAKE_CPF)).challengeId).toBeNull();
  });

  it("visão geral, contrato e telemedicina mandam só o token da sessão", async () => {
    const { invoke, calls } = fakeInvoke({
      portal: RAW_OVERVIEW,
      "portal-document": { url: "https://storage.exemplo.test/assinado" },
      "portal-telemedicine": { url: "https://tele.exemplo.test/acesso" },
    });
    const api = portal.createFamilyPortalApi(invoke, "tenant-teste");
    expect((await api.overview("token-1")).plans).toHaveLength(1);
    expect(await api.contractLink("token-1", "contrato-1")).toBe(
      "https://storage.exemplo.test/assinado",
    );
    expect(await api.telemedicineLink("token-1", "m-1")).toBe("https://tele.exemplo.test/acesso");
    expect(calls.map(({ name: _name, ...body }) => body)).toEqual([
      { action: "portal", token: "token-1" },
      { action: "portal-document", token: "token-1", contractId: "contrato-1" },
      { action: "portal-telemedicine", token: "token-1", memberId: "m-1" },
    ]);
  });

  it("link que não é https é recusado", async () => {
    const { invoke } = fakeInvoke({ "portal-telemedicine": { url: "javascript:alert(1)" } });
    const api = portal.createFamilyPortalApi(invoke, "tenant-teste");
    await expect(api.telemedicineLink("token-1", "m-1")).rejects.toThrow(/Link indisponível/);
    expect(() => portal.safeLink("http://site.test/x")).toThrow();
    expect(portal.safeLink("http://localhost:8787/mock")).toBe("http://localhost:8787/mock");
  });

  it("sessão vencida no servidor vira aviso de sessão expirada", async () => {
    const { invoke } = fakeInvoke({ portal: new Error("Sessão expirada ou inválida.") });
    const api = portal.createFamilyPortalApi(invoke, "tenant-teste");
    const caught = await api.overview("token-velho").catch((error: unknown) => error);
    expect(caught).toBeInstanceOf(PortalError);
    expect((caught as InstanceType<typeof PortalError>).kind).toBe("SESSION_EXPIRED");
  });
});

// ---------------------------------------------------------------------------
// Tela
// ---------------------------------------------------------------------------

let root: Root | undefined;
let container: HTMLDivElement | undefined;
const originalUseMocks = env.useMocks;

beforeEach(() => {
  container = document.createElement("div");
  document.body.append(container);
  root = createRoot(container);
});

afterEach(async () => {
  await act(async () => root?.unmount());
  container?.remove();
  root = undefined;
  container = undefined;
  env.useMocks = originalUseMocks;
  runtime.modules = [];
});

async function flush() {
  for (let index = 0; index < 6; index += 1) {
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
  }
}

async function render(element: React.ReactElement) {
  await act(async () => {
    root?.render(<MemoryRouter initialEntries={["/portal"]}>{element}</MemoryRouter>);
  });
  await flush();
}

function screen(): string {
  return container?.textContent ?? "";
}

function setValue(element: HTMLInputElement, value: string) {
  Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, "value")?.set?.call(element, value);
  element.dispatchEvent(new Event("input", { bubbles: true }));
}

function button(label: string): HTMLButtonElement {
  const found = Array.from(container?.querySelectorAll("button") ?? []).find((item) =>
    item.textContent?.includes(label),
  );
  if (!found) throw new Error(`Botão "${label}" não encontrado em: ${screen()}`);
  return found;
}

async function submit(form: HTMLFormElement | null | undefined) {
  await act(async () => {
    form?.dispatchEvent(new Event("submit", { bubbles: true, cancelable: true }));
  });
  await flush();
}

function fakeApi(overrides: Partial<ReturnType<typeof portal.createFamilyPortalApi>> = {}) {
  return {
    requestCode: vi.fn(async () => ({
      challengeId: "desafio-1",
      destinationMasked: "(41) *****-0000",
    })),
    verifyCode: vi.fn(async () => ({ token: "token-1", expiresAt: Date.now() + 15 * 60_000 })),
    overview: vi.fn(async () => portal.normalizeFamilyPortal(RAW_OVERVIEW)),
    contractLink: vi.fn(async () => "https://storage.exemplo.test/assinado"),
    telemedicineLink: vi.fn(async () => "https://tele.exemplo.test/acesso"),
    ...overrides,
  };
}

describe("portal da família: demonstração continua igual", () => {
  it("na demonstração, a empresa de planos vê a tela fictícia", async () => {
    env.useMocks = true;
    runtime.modules = PLAN_MODULES;
    await render(<PortalPage />);
    expect(screen()).toContain("Ambiente de demonstração segura");
    expect(screen()).toContain("Plano funerário");
    expect(screen()).not.toContain("Entrar no portal");
  });

  it("fora da demonstração, a empresa de planos vê o portal real", async () => {
    env.useMocks = false;
    runtime.modules = PLAN_MODULES;
    await render(<PortalPage />);
    expect(screen()).toContain("Entrar no portal");
    expect(screen()).toContain("CPF do titular");
    expect(screen()).not.toContain("demonstração");
  });

  it("fora da demonstração, empresa de veículos não recebe o portal da família", async () => {
    env.useMocks = false;
    runtime.modules = VEHICLE_MODULES;
    await render(<PortalPage />);
    expect(screen()).not.toContain("Entrar no portal");
    expect(screen()).not.toMatch(/fam[íi]lia|funer|telemedicina|dependente|car[êe]ncia/i);
  });
});

describe("portal da família: fluxo da tela", () => {
  async function enter(api: ReturnType<typeof fakeApi>) {
    runtime.modules = PLAN_MODULES;
    await render(<FamilyPortalPage api={api} />);
    setValue(container!.querySelector<HTMLInputElement>('input[name="cpf"]')!, FAKE_CPF);
    await submit(container?.querySelector("form"));
    expect(screen()).toContain("(41) *****-0000");
    setValue(container!.querySelector<HTMLInputElement>('input[name="code"]')!, "123456");
    await submit(container?.querySelector("form"));
  }

  it("CPF inválido nem chama o servidor", async () => {
    const api = fakeApi();
    runtime.modules = PLAN_MODULES;
    await render(<FamilyPortalPage api={api} />);
    setValue(container!.querySelector<HTMLInputElement>('input[name="cpf"]')!, "11111111111");
    await submit(container?.querySelector("form"));
    expect(screen()).toContain("Confira o CPF");
    expect(api.requestCode).not.toHaveBeenCalled();
  });

  it("depois do código, mostra plano, carência, dependentes, mensalidades e telemedicina", async () => {
    const api = fakeApi();
    await enter(api);
    expect(api.verifyCode).toHaveBeenCalledWith("desafio-1", "123456", 15);
    expect(api.overview).toHaveBeenCalledWith("token-1");
    const text = screen();
    expect(text).toContain("Olá, Titular Exemplo");
    expect(text).toContain("Plano Exemplo Família");
    expect(text).toContain("Translado · Em carência até 30/11/2026");
    expect(text).toContain("Assistência funeral · Liberado desde 01/07/2026");
    expect(text).toContain("Dependente Exemplo");
    expect(text).toContain("Filho(a)");
    expect(text).toContain("Vencida");
    expect(text).toContain("Pagar com Pix ou boleto");
    expect(text).toContain("Acessar telemedicina");
    expect(container?.querySelector('a[href="/segunda-via"]')).not.toBeNull();
  });

  it("contrato abre por link assinado pedido na hora", async () => {
    const api = fakeApi();
    await enter(api);
    await act(async () => button("Ver contrato (PDF)").click());
    await flush();
    expect(api.contractLink).toHaveBeenCalledWith("token-1", "contrato-1");
    const link = container?.querySelector<HTMLAnchorElement>(
      'a[href="https://storage.exemplo.test/assinado"]',
    );
    expect(link?.textContent).toContain("Abrir contrato (PDF)");
    expect(link?.rel).toContain("noopener");
  });

  it("telemedicina abre pelo link pedido na hora", async () => {
    const api = fakeApi();
    await enter(api);
    await act(async () => button("Acessar telemedicina").click());
    await flush();
    expect(api.telemedicineLink).toHaveBeenCalledWith("token-1", "m-1");
    expect(container?.querySelector('a[href="https://tele.exemplo.test/acesso"]')).not.toBeNull();
  });

  it("sessão vencida apaga os dados da tela", async () => {
    const api = fakeApi({
      contractLink: vi.fn(async () => {
        throw new PortalError("SESSION_EXPIRED", "Sua sessão expirou.");
      }),
    });
    await enter(api);
    await act(async () => button("Ver contrato (PDF)").click());
    await flush();
    expect(screen()).toContain("Sua sessão terminou");
    expect(screen()).not.toContain("Dependente Exemplo");
  });

  it("sair apaga os dados e volta ao CPF", async () => {
    const api = fakeApi();
    await enter(api);
    await act(async () => button("Sair").click());
    await flush();
    expect(screen()).toContain("Entrar no portal");
    expect(screen()).not.toContain("Titular Exemplo");
  });
});
