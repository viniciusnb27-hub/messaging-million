// @vitest-environment jsdom
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const rpc = vi.fn();
vi.mock("@/integrations/supabase/client", () => ({
  supabase: { rpc: (...a: unknown[]) => rpc(...a) },
}));

const runtime = vi.hoisted(() => ({ flags: {} as Record<string, boolean> }));
vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    isError: false,
    data: {
      empresaId: "emp-1",
      roles: ["supervisor"],
      capabilities: [],
      featureFlags: runtime.flags,
    },
  }),
}));

import { FranquiaAvisosSino } from "@/components/eva/FranquiaAvisosSino";
import FranquiaUnidadeV11Page from "@/pages/v11/FranquiaUnidadeV11Page";

const painel = {
  enabled: true,
  businessUnitId: "bu-1",
  unidade: "Franquia Teste",
  escopo: "supervisor",
  equipe: [
    {
      userId: "u1",
      nome: "Juliana",
      papel: "supervisor",
      ativo: true,
      tipoContrato: "CLT",
      indicador: false,
      disponivel: true,
      metaCents: 500000,
      metaOrigem: "padrao_franquia",
    },
  ],
};

function envolver(ui: React.ReactNode) {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <MemoryRouter>{ui}</MemoryRouter>
    </QueryClientProvider>,
  );
}

describe("telas da unidade da franquia", () => {
  afterEach(cleanup);
  beforeEach(() => {
    rpc.mockReset();
    runtime.flags = {
      "eva.franquia_equipe": true,
      "eva.franquia_comissao_regras": true,
      "eva.franquia_desconto_aprovacao": true,
      "eva.franquia_aviso_vendedor": true,
    };
  });

  it("painel da unidade mostra equipe, comissão prevista e descontos e deixa o supervisor decidir", async () => {
    rpc.mockImplementation((name: string) => {
      const data: Record<string, unknown> = {
        eva_franquia_painel_unidade: painel,
        eva_franquia_comissao_prevista: {
          enabled: true,
          vendedores: [
            {
              userId: "u1",
              nome: "Juliana",
              tipoContrato: "CLT",
              producaoCents: 14990,
              vendasPagasNoMes: 1,
              comissaoDoMesCents: 5000,
              comissaoPrevistaCents: 10000,
              status: "ok",
            },
          ],
          totais: { comissaoDoMesCents: 5000, comissaoPrevistaCents: 10000 },
        },
        eva_franquia_descontos: {
          enabled: true,
          pedidos: [
            {
              pedidoId: "p1",
              leadId: "l1",
              lead: "Maria",
              solicitadoPor: "u2",
              solicitante: "Pedro",
              descontoBps: 1000,
              motivo: "Fechar hoje",
              status: "pendente",
              decisor: null,
              nota: null,
            },
          ],
        },
        eva_franquia_desconto_decidir: { ok: true },
      };
      return Promise.resolve({ data: data[name] ?? null, error: null });
    });
    envolver(<FranquiaUnidadeV11Page />);
    await waitFor(() => expect(screen.getByText("Equipe e metas do mês")).toBeTruthy());
    expect(await screen.findByText("Comissão prevista")).toBeTruthy();
    expect(await screen.findByText(/Pedido de Pedro: Fechar hoje/)).toBeTruthy();
    fireEvent.click(screen.getByText("Aprovar"));
    await waitFor(() =>
      expect(rpc).toHaveBeenCalledWith("eva_franquia_desconto_decidir", {
        p_empresa_id: "emp-1",
        p_pedido_id: "p1",
        p_aprovar: true,
        p_nota: null,
      }),
    );
  });

  it("flag da F8 desligada: o painel avisa que não foi liberado e não mostra cartões", async () => {
    rpc.mockResolvedValue({ data: { enabled: false }, error: null });
    runtime.flags = {};
    envolver(<FranquiaUnidadeV11Page />);
    await waitFor(() => expect(screen.getByText(/ainda não foi liberado/)).toBeTruthy());
    expect(screen.queryByText("Comissão prevista")).toBeNull();
  });

  it("sino: sem a flag não chama a RPC; com a flag mostra o aviso e marca como lido", async () => {
    runtime.flags = {};
    const sem = envolver(
      <FranquiaAvisosSino context={{ empresaId: "emp-1", featureFlags: runtime.flags } as never} />,
    );
    expect(rpc).not.toHaveBeenCalled();
    sem.unmount();

    runtime.flags = { "eva.franquia_aviso_vendedor": true };
    rpc.mockImplementation((name: string) =>
      Promise.resolve({
        data:
          name === "eva_franquia_meus_avisos"
            ? {
                enabled: true,
                avisos: [
                  {
                    avisoId: "a1",
                    tipo: "lead_recebido",
                    leadId: "l1",
                    lead: "Maria",
                    criadoEm: "2026-10-29T10:00:00Z",
                    lidoEm: null,
                  },
                ],
              }
            : { lido: true },
        error: null,
      }),
    );
    envolver(
      <FranquiaAvisosSino context={{ empresaId: "emp-1", featureFlags: runtime.flags } as never} />,
    );
    const botao = await screen.findByLabelText("Avisos da unidade: 1 novos");
    fireEvent.click(botao);
    expect(await screen.findByText("Lead novo para você")).toBeTruthy();
    fireEvent.click(screen.getByText("Marcar como lido"));
    await waitFor(() =>
      expect(rpc).toHaveBeenCalledWith("eva_franquia_aviso_lido", {
        p_empresa_id: "emp-1",
        p_aviso_id: "a1",
      }),
    );
  });
});
