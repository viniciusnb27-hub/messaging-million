import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import userEvent from "@testing-library/user-event";
import { afterEach, describe, expect, it, vi } from "vitest";
import { NodeEditorPanel } from "@/components/eva/fluxos/editores";
import type { EditorDados } from "@/components/eva/fluxos/editores";
import type { ClienteRpc } from "@/lib/eva/fluxos/persistencia";
import type { FlowGraph, FlowNode, TipoNo } from "@/lib/eva/fluxos/tipos-no";

vi.mock("@/integrations/supabase/client", () => ({ supabase: { rpc: vi.fn(), from: vi.fn() } }));

const dados: EditorDados = {
  agentes: [
    {
      id: "a1",
      name: "Eva Vendas",
      type: "receptive",
      status: "active",
      prompt_compiled: "Você é a Eva e vende com carinho.",
    },
  ],
  etapas: [
    {
      funnel_key: "NOVO_LEAD",
      name: "Novo lead",
      funnel_block: "VENDA",
      funnel_mode: "LIVRE",
      position: 1,
    },
    {
      funnel_key: "CLIENTE_ATIVO",
      name: "Cliente ativo",
      funnel_block: "CLIENTES",
      funnel_mode: "AUTOMATICA",
      position: 2,
    },
  ],
  vendedores: [{ id: "v1", nome: "Carla" }],
  filas: [],
  produtos: [{ id: "MOBIMEDICAL", nome: "MobiMedical" }],
  chips: [{ id: "c1", nome: "Chip 1" }],
  campanhas: [],
  modelos: [{ chave: "dunning.D0", nome: "Cobrança: vence hoje", texto: "Oi {nome}, vence hoje." }],
};

const no = (
  type: TipoNo,
  config: Record<string, unknown> = {},
  label = "Nó de teste",
): FlowNode => ({
  id: "n1",
  type,
  label,
  position: { x: 0, y: 0 },
  config,
});
const grafoDe = (n: FlowNode): FlowGraph => ({ nodes: [n], edges: [] });

function montar(
  n: FlowNode,
  opcoes: { kind?: "SISTEMA" | "CUSTOM"; cliente?: ClienteRpc; somenteLeitura?: boolean } = {},
) {
  const chamadas: string[] = [];
  const cliente: ClienteRpc =
    opcoes.cliente ??
    ({
      rpc: async (fn: string) => {
        chamadas.push(fn);
        return {
          data: { ok: true, leadStepsMinutes: [60, 1440, 4320], proposalStepsMinutes: [1440] },
          error: null,
        };
      },
    } as ClienteRpc);
  const onSaved = vi.fn();
  render(
    <NodeEditorPanel
      node={n}
      graph={grafoDe(n)}
      flow={{ id: "f1", kind: opcoes.kind ?? "CUSTOM", empresaId: "e1" }}
      dados={dados}
      cliente={cliente}
      somenteLeitura={opcoes.somenteLeitura}
      onSaved={onSaved}
      onClose={() => undefined}
    />,
  );
  return { chamadas, onSaved };
}

afterEach(cleanup);

describe("editores dos nós", () => {
  it("renderiza um editor para cada tipo", () => {
    const tipos: TipoNo[] = [
      "gatilho",
      "agente",
      "mensagem",
      "espera",
      "condicao",
      "etapa_crm",
      "financeiro",
      "humano",
      "vendedor",
      "fim",
    ];
    for (const t of tipos) {
      const { unmount } = render(
        <NodeEditorPanel
          node={no(t)}
          graph={grafoDe(no(t))}
          flow={{ id: "f", kind: "CUSTOM", empresaId: "e" }}
          dados={dados}
          onSaved={() => undefined}
          onClose={() => undefined}
        />,
      );
      expect(screen.getByRole("button", { name: "Salvar" })).toBeInTheDocument();
      unmount();
    }
  });

  it("espera: mostra erro em português ao salvar com valor inválido", async () => {
    const { chamadas } = montar(no("espera", { horas: 0 }));
    await userEvent.click(screen.getByRole("button", { name: "Salvar" }));
    expect((await screen.findAllByRole("alert"))[0]).toHaveTextContent(/mínima/);
    expect(chamadas).toHaveLength(0);
  });

  it("mensagem: prévia com variável trocada e voz", async () => {
    montar(no("mensagem", { texto: "Oi *{nome}*!", canal: "whatsapp", voz: false }));
    expect(screen.getByTestId("previa-whatsapp")).toHaveTextContent("Oi Ana!");
    await userEvent.click(screen.getByRole("switch"));
    expect(screen.getByTestId("previa-whatsapp")).toHaveTextContent(/mensagem de voz/);
  });

  it("mensagem: botão de variável insere no texto", async () => {
    montar(no("mensagem", { texto: "Olá ", canal: "whatsapp" }));
    await userEvent.click(screen.getByRole("button", { name: "{link}" }));
    expect((screen.getByLabelText("Mensagem") as HTMLTextAreaElement).value).toContain("{link}");
  });

  it("agente: mostra o prompt real e o atalho para abrir", async () => {
    montar(no("agente", { agent_id: "a1" }));
    expect(screen.getByTestId("agente-prompt")).toHaveTextContent(/vende com carinho/);
    expect(screen.getByRole("link", { name: /Abrir prompt do agente/ })).toHaveAttribute(
      "href",
      "/agents?agente=a1",
    );
  });

  it("gatilho: porta sem integração aparece como Em preparação", () => {
    montar(no("gatilho", { event: "entrada_instagram" }));
    expect(screen.getAllByText("Em preparação").length).toBeGreaterThan(0);
    expect(screen.getByLabelText("Produto")).toBeInTheDocument();
    expect(screen.getByLabelText("UTM de origem")).toBeInTheDocument();
  });

  it("etapa do funil: lista as etapas reais e trava a automática", () => {
    montar(no("etapa_crm", {}));
    expect(screen.getByLabelText("Novo lead")).toBeEnabled();
    expect(screen.getByLabelText(/Cliente ativo/)).toBeDisabled();
  });

  it("vendedor: lembrete fixo, padrões já marcados e ajustáveis", async () => {
    montar(no("vendedor", {}));
    expect(
      screen.getByText(/O vendedor só pré-monta a proposta. O cliente paga no portal./),
    ).toBeInTheDocument();
    expect(screen.getByLabelText("Empresa com 5 ou mais vidas")).toBeChecked();
    expect(screen.getByLabelText("Reclamação ou insatisfação")).toBeChecked();
    expect((screen.getByLabelText("Voltas de objeção") as HTMLInputElement).value).toBe("3");
    expect((screen.getByLabelText("Horas com link não pago") as HTMLInputElement).value).toBe("48");
    expect((screen.getByLabelText("Vezes que voltou") as HTMLInputElement).value).toBe("3");
    expect(screen.getByLabelText("Vidas do plano anual ou família")).toBeDisabled();
    expect(
      (screen.getByLabelText("Prazo do vendedor (horas úteis)") as HTMLInputElement).value,
    ).toBe("2");
    await userEvent.click(screen.getByLabelText("Empresa com 5 ou mais vidas"));
    expect(screen.getByLabelText("Empresa com 5 ou mais vidas")).not.toBeChecked();
    fireEvent.change(screen.getByLabelText("Voltas de objeção"), { target: { value: "5" } });
    expect((screen.getByLabelText("Voltas de objeção") as HTMLInputElement).value).toBe("5");
    expect(screen.getByText(/Sobe para a Diretoria/)).toBeInTheDocument();
  });

  it("CUSTOM: salvar grava o rascunho do fluxo", async () => {
    const { chamadas, onSaved } = montar(no("fim", { resultado: "ganho" }));
    await userEvent.click(screen.getByRole("button", { name: "Salvar" }));
    await waitFor(() => expect(onSaved).toHaveBeenCalled());
    expect(chamadas).toEqual(["eva_flow_save_draft"]);
  });

  it("SISTEMA: lê o valor real, grava na configuração real e registra a versão", async () => {
    const binding = { kind: "followup_passo", lista: "lead", indice: 0 };
    const { chamadas, onSaved } = montar(no("espera", { horas: 3, binding }), { kind: "SISTEMA" });
    await waitFor(() =>
      expect((screen.getByLabelText("Esperar") as HTMLInputElement).value).toBe("1"),
    );
    fireEvent.change(screen.getByLabelText("Esperar"), { target: { value: "2" } });
    await userEvent.click(screen.getByRole("button", { name: "Salvar" }));
    await waitFor(() => expect(onSaved).toHaveBeenCalled());
    expect(chamadas).toEqual([
      "eva_followup_steps_get",
      "eva_followup_steps_get",
      "eva_followup_steps_set",
      "eva_flow_save_draft",
    ]);
  });

  it("celular: só visualiza, sem botão de salvar", () => {
    montar(no("fim", { resultado: "ganho" }), { somenteLeitura: true });
    expect(screen.queryByRole("button", { name: "Salvar" })).toBeNull();
    expect(screen.getByText(/só pode ser visto/)).toBeInTheDocument();
  });
});
