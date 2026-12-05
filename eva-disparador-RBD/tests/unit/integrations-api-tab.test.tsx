import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import AdminIntegrationsV11Page from "@/pages/v11/AdminIntegrationsV11Page";

const state = vi.hoisted(() => ({
  flags: {} as Record<string, boolean>,
  roles: ["c_level"] as string[],
  channelError: false,
  refetch: undefined as unknown as ReturnType<typeof vi.fn>,
}));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: {
      empresaId: "empresa-1",
      ownerCLevel: true,
      roles: state.roles,
      capabilities: ["integrations.read"],
      featureFlags: state.flags,
    },
  }),
}));
vi.mock("@/components/integrations/use-integrations-data", () => ({
  useIntegrationsData: () => ({
    badges: {},
    running: null,
    summary: "",
    verifyEverything: vi.fn(),
  }),
}));
vi.mock("@/components/integrations/SpendLimitCard", () => ({ AiSpendLimitsSection: () => null }));
vi.mock("@/components/integrations/InfraBillingPanel", () => ({ InfraBillingPanel: () => null }));
vi.mock("@/components/integrations/IntegrationDetail", () => ({ IntegrationDetail: () => null }));
vi.mock("@/components/integrations/IntegrationsGrid", () => ({
  IntegrationsGrid: () => <div data-testid="integrations-grid" />,
  VerifyAllBar: () => null,
}));
vi.mock("@/components/eva/integrations/ApiManagerPanel", () => ({
  ApiManagerPanel: () => <div>Painel do Gestor de API</div>,
}));
vi.mock("@/components/integrations/SentryStatusCard", () => ({
  SENTRY_INTEGRATION_KEY: "sentry",
  SentryStatusCard: () => <div>Cartão do Sentry</div>,
}));
vi.mock("@/components/integrations/mobipedidos/google-business/GoogleBusinessCard", () => ({
  GoogleBusinessCard: () => <div>Cartão do Google Business</div>,
}));
vi.mock("@/components/eva/ChannelHealthSection", () => ({
  ChannelHealthCard: () => <div>Cartão da Saúde dos canais</div>,
}));
vi.mock("@/components/integrations/mobipedidos/mobipedidos-od-pedidos", () => ({
  default: ({ empresaId }: { empresaId: string }) => <div>Painel Pedidos OD {empresaId}</div>,
}));
vi.mock("@/components/integrations/mobipedidos/mobipedidos-od-order-api", () => ({
  default: () => <div>Painel Order API</div>,
}));
vi.mock("@/components/integrations/mobipedidos/mobipedidos-logistica", () => ({
  default: () => <div>Painel Entregadores</div>,
}));
vi.mock("@/components/integrations/mobipedidos/mobipedidos-ifood-reviews", () => ({
  default: ({ empresaId }: { empresaId?: string }) => <div>Painel iFood {empresaId}</div>,
}));
vi.mock("@/hooks/useSystemHealth", () => ({
  useChannelHealth: () => ({
    data: undefined,
    isLoading: false,
    isError: state.channelError,
    refetch: state.refetch,
  }),
}));

const renderAt = (url: string) =>
  render(
    <MemoryRouter initialEntries={[url]}>
      <AdminIntegrationsV11Page />
    </MemoryRouter>,
  );

describe("aba Gestor de API em Integrações", () => {
  afterEach(cleanup);
  beforeEach(() => {
    state.flags = { "eva.integrations_center": true, "eva.api_manager": true };
    state.roles = ["c_level"];
  });

  it("aparece com a flag ligada e abre o painel em ?aba=api", async () => {
    renderAt("/integracoes?aba=api");
    expect(screen.getByRole("link", { name: "Gestor de API" })).toBeInTheDocument();
    expect(await screen.findByText("Painel do Gestor de API")).toBeInTheDocument();
    expect(screen.queryByTestId("integrations-grid")).not.toBeInTheDocument();
  });

  it("mostra a grade de serviços por padrão", () => {
    renderAt("/integracoes");
    expect(screen.getByTestId("integrations-grid")).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Gestor de API" })).toBeInTheDocument();
  });

  it("some sem a flag, mesmo com ?aba=api", () => {
    state.flags = { "eva.integrations_center": true };
    renderAt("/integracoes?aba=api");
    expect(screen.queryByRole("link", { name: "Gestor de API" })).not.toBeInTheDocument();
    expect(screen.queryByText("Painel do Gestor de API")).not.toBeInTheDocument();
    expect(screen.getByTestId("integrations-grid")).toBeInTheDocument();
  });

  it("some para papel fora de admin e c_level", () => {
    state.roles = ["seller"];
    renderAt("/integracoes");
    expect(screen.queryByRole("link", { name: "Gestor de API" })).not.toBeInTheDocument();
  });
});

describe("abas Sentry, Google Business e Saúde dos canais em Integrações", () => {
  afterEach(cleanup);
  beforeEach(() => {
    state.channelError = false;
    state.refetch = vi.fn();
    state.flags = { "eva.integrations_center": true };
    state.roles = ["c_level"];
  });

  it("aparecem para c_level com eva.integrations_center ligada", async () => {
    renderAt("/integracoes?aba=sentry");
    expect(screen.getByRole("link", { name: "Sentry" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Google Business" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Saúde dos canais" })).toBeInTheDocument();
    expect(await screen.findByText("Cartão do Sentry")).toBeInTheDocument();
  });

  it("mostra o estado de erro quando a saúde dos canais falha", async () => {
    state.channelError = true;
    renderAt("/integracoes?aba=channel_health");
    expect(await screen.findByText(/Não foi possível ler a saúde dos canais/)).toBeInTheDocument();
    expect(screen.queryByText("Cartão da Saúde dos canais")).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /Tentar de novo|Tentar novamente/ }));
    expect(state.refetch).toHaveBeenCalled();
  });

  it("abrem o cartão de Google Business e de Saúde dos canais", async () => {
    renderAt("/integracoes?aba=google-business");
    expect(await screen.findByText("Cartão do Google Business")).toBeInTheDocument();
    cleanup();
    renderAt("/integracoes?aba=channel_health");
    expect(await screen.findByText("Cartão da Saúde dos canais")).toBeInTheDocument();
  });

  it("somem para papel fora da lista", () => {
    state.roles = ["seller"];
    renderAt("/integracoes");
    expect(screen.queryByRole("link", { name: "Sentry" })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Google Business" })).not.toBeInTheDocument();
    expect(screen.queryByRole("link", { name: "Saúde dos canais" })).not.toBeInTheDocument();
  });

  it("Saúde dos canais some para admin, mas Sentry e Google Business ficam", () => {
    state.roles = ["admin"];
    renderAt("/integracoes");
    expect(screen.queryByRole("link", { name: "Saúde dos canais" })).not.toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Sentry" })).toBeInTheDocument();
    expect(screen.getByRole("link", { name: "Google Business" })).toBeInTheDocument();
  });
});

describe("abas Open Delivery, Order API, Entregadores e Avaliações iFood", () => {
  const nomes = [
    "Pedidos Open Delivery",
    "Order API para PDVs",
    "Entregadores parceiros",
    "Avaliações iFood",
  ];
  afterEach(cleanup);
  beforeEach(() => {
    state.flags = { "eva.integrations_center": true };
    state.roles = ["c_level"];
  });

  it("aparecem para c_level com eva.integrations_center ligada", () => {
    renderAt("/integracoes");
    for (const nome of nomes) {
      expect(screen.getByRole("link", { name: nome })).toBeInTheDocument();
    }
  });

  it("abrem cada painel, com a empresa do runtime onde o painel pede", async () => {
    renderAt("/integracoes?aba=mobipedidos-od-pedidos");
    expect(await screen.findByText("Painel Pedidos OD empresa-1")).toBeInTheDocument();
    cleanup();
    renderAt("/integracoes?aba=mobipedidos-od-order-api");
    expect(await screen.findByText("Painel Order API")).toBeInTheDocument();
    cleanup();
    renderAt("/integracoes?aba=mobipedidos-logistica");
    expect(await screen.findByText("Painel Entregadores")).toBeInTheDocument();
    cleanup();
    renderAt("/integracoes?aba=mobipedidos-ifood-reviews");
    expect(await screen.findByText("Painel iFood empresa-1")).toBeInTheDocument();
  });

  it("somem para papel fora da lista", () => {
    state.roles = ["seller"];
    renderAt("/integracoes");
    for (const nome of nomes) {
      expect(screen.queryByRole("link", { name: nome })).not.toBeInTheDocument();
    }
  });
});
