import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, describe, expect, it, vi } from "vitest";
import AdsIntegrationsV11Page from "@/pages/v11/AdsIntegrationsV11Page";

const mocks = vi.hoisted(() => ({
  status: null as unknown,
  statusError: null as Error | null,
  readiness: [] as unknown,
  readinessError: null as Error | null,
  setFlag: vi.fn(async () => ({ key: "eva.meta_ads", enabled: true, updatedAt: null })),
  save: vi.fn(async () => ({})),
  remove: vi.fn(async () => undefined),
  test: vi.fn(async () => ({
    ok: true,
    state: "verified",
    reason: "authenticated",
    message: "Conexão confirmada: o provedor aceitou a credencial.",
  })),
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "empresa-1", ownerCLevel: true },
  }),
}));
vi.mock("@/lib/eva/roas", () => ({
  fetchRoasReport: vi.fn(async () => ({
    start: "",
    end: "",
    rows: [{ channel: "ANUNCIO_META", spendCents: 12345 }],
    totals: {},
  })),
}));
vi.mock("@/lib/eva/ads-integrations", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/eva/ads-integrations")>();
  return {
    ...actual,
    fetchAdsIntegrationsStatus: vi.fn(async () => {
      if (mocks.statusError) throw mocks.statusError;
      return actual.parseAdsIntegrationsStatus(mocks.status);
    }),
    fetchAcquisitionReadiness: vi.fn(async () => {
      if (mocks.readinessError) throw mocks.readinessError;
      return actual.parseReadiness(mocks.readiness);
    }),
    setAdsFlag: (...args: unknown[]) => (mocks.setFlag as (...a: unknown[]) => unknown)(...args),
    saveAdsCredential: (...args: unknown[]) =>
      (mocks.save as (...a: unknown[]) => unknown)(...args),
    removeAdsCredential: (...args: unknown[]) =>
      (mocks.remove as (...a: unknown[]) => unknown)(...args),
    testAdsConnection: (...args: unknown[]) =>
      (mocks.test as (...a: unknown[]) => unknown)(...args),
  };
});

const channel = (
  name: string,
  flag: string,
  secret: string,
  extra: Record<string, unknown> = {},
) => ({
  channel: name,
  flags: [{ key: flag, enabled: false, updatedAt: null }],
  credentials: [{ secretName: secret, required: true, kind: "secret", configured: false }],
  lastSyncAt: null,
  lastError: null,
  lastCheck: null,
  ...extra,
});
const statusFor = (diretoria: boolean) => ({
  diretoria,
  generatedAt: "2026-10-26T15:00:00Z",
  spendFlag: { key: "eva.ads_spend_import", enabled: false, updatedAt: null },
  channels: [
    channel("meta_ads", "eva.meta_ads", "META_ADS_ACCESS_TOKEN", {
      credentials: [
        {
          secretName: "META_ADS_ACCESS_TOKEN",
          required: true,
          kind: "secret",
          configured: true,
          configuredAt: "2026-10-25T12:00:00Z",
          last4: "z9y8",
        },
      ],
    }),
    channel("google_ads", "eva.google_ads_sync", "GOOGLE_ADS_DEVELOPER_TOKEN"),
    channel("conversions", "eva.ads_conversions", "META_CAPI_ACCESS_TOKEN"),
    channel("whatsapp_cloud", "eva.whatsapp_cloud", "WHATSAPP_CLOUD_ACCESS_TOKEN", {
      lastError: { code: "whatsapp_cloud_credential_rejected", at: "2026-10-26T10:00:00Z" },
    }),
  ],
});

afterEach(() => {
  cleanup();
  mocks.statusError = null;
  mocks.readiness = [];
  mocks.readinessError = null;
  vi.clearAllMocks();
});

function renderPage() {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>
        <AdsIntegrationsV11Page />
      </MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("tela Integrações → Anúncios", () => {
  it("mostra os quatro canais, o gasto do ROI e só o final da credencial", async () => {
    mocks.status = statusFor(true);
    renderPage();
    expect(await screen.findByRole("heading", { name: "Meta Ads" })).toBeTruthy();
    for (const title of ["Google Ads", "Conversões", "WhatsApp oficial"])
      expect(screen.getByRole("heading", { name: title })).toBeTruthy();
    expect(screen.getByText("Salva em 25/10/2026 · final z9y8")).toBeTruthy();
    expect(screen.getByText(/A Meta recusou o token do WhatsApp oficial/)).toBeTruthy();
    await waitFor(() => expect(screen.getAllByText("R$ 123,45").length).toBe(2));
    const roi = screen.getByRole("link", { name: /ROI e campanhas/ });
    expect(roi.getAttribute("href")).toBe("/crm/aquisicao");
    expect(document.body.textContent).not.toMatch(/META_ADS_ACCESS_TOKEN|eva\.meta_ads/);
  });

  it("ligar a chave pede motivo e chama a RPC com ele", async () => {
    mocks.status = statusFor(true);
    renderPage();
    await screen.findByRole("heading", { name: "Meta Ads" });
    fireEvent.click(screen.getAllByRole("button", { name: /^Ligar$/ })[0]);
    // Com o diálogo aberto, o resto da tela fica fora da árvore acessível.
    const confirm = await screen.findByRole("button", { name: "Ligar" });
    fireEvent.click(confirm);
    expect(await screen.findByText(/pelo menos 5 letras/)).toBeTruthy();
    expect(mocks.setFlag).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Campanha de novembro" },
    });
    fireEvent.click(confirm);
    await waitFor(() =>
      expect(mocks.setFlag).toHaveBeenCalledWith({
        empresaId: "empresa-1",
        flagKey: "eva.meta_ads",
        enabled: true,
        reason: "Campanha de novembro",
      }),
    );
  });

  it("colar credencial manda o valor uma vez e o campo é de senha", async () => {
    mocks.status = statusFor(true);
    renderPage();
    await screen.findByRole("heading", { name: "Meta Ads" });
    fireEvent.click(screen.getByRole("button", { name: /Colar: Token de desenvolvedor/ }));
    const input = (await screen.findByLabelText("Valor")) as HTMLInputElement;
    expect(input.type).toBe("password");
    fireEvent.change(input, { target: { value: "dev-token-0123456789" } });
    fireEvent.change(screen.getByLabelText("Motivo (fica registrado)"), {
      target: { value: "Conta nova do Google" },
    });
    fireEvent.click(screen.getByRole("button", { name: "Salvar" }));
    await waitFor(() =>
      expect(mocks.save).toHaveBeenCalledWith({
        empresaId: "empresa-1",
        secretName: "GOOGLE_ADS_DEVELOPER_TOKEN",
        value: "dev-token-0123456789",
        reason: "Conta nova do Google",
      }),
    );
  });

  it("testar conexão mostra o resultado em português", async () => {
    mocks.status = statusFor(true);
    renderPage();
    await screen.findByRole("heading", { name: "Meta Ads" });
    fireEvent.click(screen.getAllByRole("button", { name: /Testar conexão/ })[0]);
    expect(await screen.findByText(/Conexão confirmada/)).toBeTruthy();
    expect(mocks.test).toHaveBeenCalledWith("empresa-1", "meta_ads");
  });

  it("quem não é Diretoria só lê: sem ligar, colar ou testar", async () => {
    mocks.status = statusFor(false);
    renderPage();
    await screen.findByRole("heading", { name: "Meta Ads" });
    expect(screen.queryByRole("button", { name: /^Ligar$/ })).toBeNull();
    expect(screen.queryByRole("button", { name: /Colar/ })).toBeNull();
    expect(screen.queryByRole("button", { name: /Testar conexão/ })).toBeNull();
    expect(screen.getAllByText("Conectar, ligar e testar ficam com a Diretoria.").length).toBe(4);
  });

  it("sem acesso de gestão mostra o aviso, e erro mostra Tentar novamente", async () => {
    mocks.statusError = new Error("Esta tela é da gestão da empresa.");
    renderPage();
    expect(await screen.findByText("Acesso restrito à gestão da empresa")).toBeTruthy();
    cleanup();
    mocks.statusError = new Error("falhou");
    renderPage();
    expect(await screen.findByRole("button", { name: "Tentar novamente" })).toBeTruthy();
  });

  describe("Prontidão da captação", () => {
    const item = (key: string, state: string, prerequisites: unknown[] = []) => ({
      key,
      state,
      lastLeadAt: null,
      lastError: null,
      prerequisites,
    });

    it("fica vermelha com o motivo em português quando há captação sem fonte", async () => {
      mocks.status = statusFor(true);
      mocks.readiness = [
        item("meta_lead_ads", "not_configured", [{ code: "sem_fonte", ok: false }]),
        item("whatsapp_ctwa", "not_configured"),
      ];
      renderPage();
      expect(await screen.findByText("Há algo ligado que não vai funcionar")).toBeTruthy();
      expect(screen.getByText(/não há nenhuma fonte ativa/)).toBeTruthy();
      expect(document.body.textContent).not.toMatch(/sem_fonte/);
    });

    it("fica verde quando as entradas recebem contatos e nada falta", async () => {
      mocks.status = statusFor(true);
      mocks.readiness = [item("landing_page", "connected", [])];
      renderPage();
      expect(await screen.findByText("Captação pronta")).toBeTruthy();
      expect(screen.getByText("Página de captação")).toBeTruthy();
    });

    it("fica amarela quando está configurado mas nenhum lead chegou", async () => {
      mocks.status = statusFor(true);
      mocks.readiness = [item("meta_lead_ads", "unknown")];
      renderPage();
      expect(await screen.findByText("Nenhuma entrada de contatos confirmada ainda")).toBeTruthy();
    });

    it("Google e WhatsApp oficial ficam neutros e fora do semáforo", async () => {
      mocks.status = statusFor(true);
      mocks.readiness = [
        item("landing_page", "connected"),
        item("google_ads", "error", [{ code: "sem_credencial", ok: false }]),
      ];
      renderPage();
      expect(await screen.findByText("Captação pronta")).toBeTruthy();
      expect(screen.getAllByText("Desligado nesta fase").length).toBeGreaterThanOrEqual(3);
    });

    it("mostra estado vazio e erro com nova tentativa", async () => {
      mocks.status = statusFor(true);
      renderPage();
      expect(await screen.findByText("Nenhuma entrada de contatos cadastrada ainda.")).toBeTruthy();
      cleanup();
      mocks.readinessError = new Error("Não consegui ler a prontidão da captação agora.");
      renderPage();
      expect(await screen.findByText(/Não consegui ler a prontidão/)).toBeTruthy();
    });
  });
});
