import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { MemoryRouter } from "react-router-dom";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { TooltipProvider } from "@/components/ui/tooltip";
import {
  registerFluxoNodeEditor,
  resetFluxoNodeEditors,
} from "@/components/eva/fluxos/node-editors";
import { registerFluxosAgentesTab, resetFluxosSlots } from "@/components/eva/fluxos/slots";
import type { FluxoCanvasProps } from "@/components/eva/fluxos/FluxoCanvas";
import { createExemploFluxosDataSource } from "@/lib/eva/fluxos/data-source";
import FluxosV11Page from "@/pages/v11/FluxosV11Page";

const state = vi.hoisted(() => ({ desktop: true }));

vi.mock("@/hooks/useEvaV11Runtime", () => ({
  useEvaV11Runtime: () => ({
    isLoading: false,
    data: { empresaId: "empresa-exemplo", userId: "dono", roles: ["c_level"], capabilities: ["*"] },
  }),
}));

// O React Flow precisa de medidas reais de tela; no jsdom o canvas vira uma lista dos nós,
// com clique para selecionar. O contrato de props é o mesmo do canvas de verdade.
vi.mock("@/components/eva/fluxos/FluxoCanvas", () => ({
  FluxoCanvas: (props: FluxoCanvasProps) => (
    <div data-testid="fluxo-canvas" data-modo={props.readOnly ? "visualizacao" : "edicao"}>
      {props.graph.nodes.map((node) => (
        <button
          key={node.id}
          type="button"
          data-testid="fluxo-no"
          data-leads={props.contagens?.nodes[node.id]?.leads ?? ""}
          data-problemas={props.problemasPorNo[node.id] ?? 0}
          data-destacado={props.destacados.has(node.id)}
          onClick={() => props.onSelectNode(node.id)}
        >
          {node.label}
        </button>
      ))}
    </div>
  ),
}));

function renderPage(url = "/fluxos") {
  const client = new QueryClient({ defaultOptions: { queries: { retry: false } } });
  return render(
    <QueryClientProvider client={client}>
      <TooltipProvider>
        <MemoryRouter initialEntries={[url]}>
          <FluxosV11Page fonte={createExemploFluxosDataSource()} />
        </MemoryRouter>
      </TooltipProvider>
    </QueryClientProvider>,
  );
}

beforeEach(() => {
  state.desktop = true;
  window.matchMedia = ((query: string) =>
    ({
      matches: state.desktop,
      media: query,
      addEventListener: () => undefined,
      removeEventListener: () => undefined,
    }) as unknown as MediaQueryList) as typeof window.matchMedia;
});

afterEach(() => {
  cleanup();
  resetFluxoNodeEditors();
  resetFluxosSlots();
});

describe("Flow e Agentes", () => {
  it("mostra o Flow com contadores ao vivo, regras e o selo do Supervisor", async () => {
    renderPage("/fluxos?modo=criacao");
    expect(screen.getByRole("heading", { name: "Flow e Agentes" })).toBeInTheDocument();
    await waitFor(() => expect(screen.getAllByTestId("fluxo-cartao").length).toBe(3));
    expect(screen.getAllByText("Venda MobiMedical").length).toBeGreaterThan(0);
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));

    // Contadores chegam do adaptador e aparecem no nó.
    await waitFor(() =>
      expect(screen.getByRole("button", { name: "Agente de venda" })).toHaveAttribute(
        "data-leads",
        "31",
      ),
    );
    // O Supervisor destaca o nó com problema e mostra o selo no topo.
    expect(screen.getByRole("button", { name: "Com vendedor" })).toHaveAttribute(
      "data-problemas",
      "1",
    );
    expect(screen.getByTestId("fluxo-acoes")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Publicar/ })).toBeEnabled();
    expect(screen.getByText("Exemplo (schema ainda não publicado)")).toBeInTheDocument();

    expect(screen.getByTestId("supervisor-selo")).toHaveTextContent("Precisa de atenção · 3");
    fireEvent.click(screen.getByTestId("supervisor-selo"));
    await waitFor(() => expect(screen.getByTestId("supervisor-problemas")).toBeInTheDocument());
    expect(screen.getAllByText(/Lead #4817/).length).toBeGreaterThan(0);
  });

  it("abre o painel lateral ao clicar, edita e marca alterações não salvas; salva como nova versão", async () => {
    renderPage("/fluxos?modo=criacao");
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    fireEvent.click(screen.getByRole("button", { name: "Follow-up 72h" }));
    const painel = await screen.findByTestId("fluxo-painel");
    expect(within(painel).getByRole("heading", { name: "Follow-up 72h" })).toBeInTheDocument();
    expect(within(painel).getByText("Grava na configuração real")).toBeInTheDocument();
    // Regras do Flow declaradas no nó, em PT-BR, na aba Regras; prévia na aba Mensagem.
    const abaRegras = within(painel).getByRole("tab", { name: /Regras/ });
    fireEvent.mouseDown(abaRegras);
    fireEvent.click(abaRegras);
    expect(await within(painel).findByText("Envio só das 8h às 20h")).toBeInTheDocument();
    expect(within(painel).getByText("SAIR vale em todos os chips")).toBeInTheDocument();
    const abaMensagem = within(painel).getByRole("tab", { name: "Mensagem" });
    fireEvent.mouseDown(abaMensagem);
    fireEvent.click(abaMensagem);
    expect(await within(painel).findByTestId("fluxo-previa-whatsapp")).toHaveTextContent(
      "followup_72h",
    );
    const abaConfigurar = within(painel).getByRole("tab", { name: "Configurar" });
    fireEvent.mouseDown(abaConfigurar);
    fireEvent.click(abaConfigurar);

    fireEvent.change(within(painel).getByLabelText("Nome do passo"), {
      target: { value: "Último lembrete" },
    });
    expect(screen.getByText("Alterações não salvas")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Último lembrete" })).toBeInTheDocument();

    fireEvent.click(screen.getByRole("button", { name: /Salvar rascunho/ }));
    await waitFor(() => expect(screen.queryByText("Alterações não salvas")).toBeNull());
    expect(screen.getByText("v4")).toBeInTheDocument();
  });

  it("simula com um lead de teste e destaca o caminho", async () => {
    renderPage();
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    fireEvent.click(screen.getByRole("button", { name: /^Simular$/ }));
    const dialogo = await screen.findByRole("dialog");
    fireEvent.click(within(dialogo).getByRole("button", { name: /Rodar simulação/ }));
    const passos = await screen.findByTestId("simulacao-passos");
    expect(within(passos).getAllByRole("listitem").length).toBeGreaterThan(5);
    expect(within(passos).getAllByText("Efeito externo").length).toBeGreaterThan(0);
    // O diálogo aberto esconde o resto da página para leitores de tela; o nó continua lá.
    expect(screen.getByRole("button", { name: "Lead novo", hidden: true })).toHaveAttribute(
      "data-destacado",
      "true",
    );
  });

  it("usa o editor registrado pela W5 e o componente da W3 na aba Agentes", async () => {
    registerFluxoNodeEditor("mensagem", ({ node }) => (
      <p data-testid="editor-w5">Editor da W5 para {node.label}</p>
    ));
    registerFluxosAgentesTab(() => <p data-testid="aba-w3">Agentes da W3</p>);
    const agentes = renderPage("/fluxos?aba=agentes");
    expect(await screen.findByTestId("aba-w3")).toBeInTheDocument();
    agentes.unmount();

    renderPage("/fluxos?aba=flow&modo=criacao");
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    fireEvent.click(screen.getByRole("button", { name: "Boas-vindas" }));
    expect(await screen.findByTestId("editor-w5")).toHaveTextContent(
      "Editor da W5 para Boas-vindas",
    );
  });

  it("lista as execuções na aba Execuções", async () => {
    renderPage("/fluxos?aba=execucoes");
    await waitFor(() => expect(screen.getByTestId("aba-execucoes-padrao")).toBeInTheDocument());
    expect(screen.getByText("Aguardando humano")).toBeInTheDocument();
  });

  it("no celular só visualiza", async () => {
    state.desktop = false;
    renderPage();
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    expect(screen.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "visualizacao");
    // Lista vertical com os números ao vivo (item 20).
    expect(screen.getByRole("list", { name: "Passos do Flow" })).toBeInTheDocument();
    await waitFor(() => expect(screen.getByText("31 agora")).toBeInTheDocument());
    expect(screen.getByTestId("fluxo-aviso-celular")).toBeInTheDocument();
    expect(screen.queryByTestId("fluxo-acoes")).toBeNull();
    fireEvent.click(screen.getByRole("button", { name: /Pagou?/ }));
    const painel = await screen.findByTestId("fluxo-painel");
    expect(within(painel).getByLabelText("Nome do passo")).toBeDisabled();
    expect(within(painel).queryByRole("button", { name: /Remover passo/ })).toBeNull();
  });

  it("tela cheia: entra, esconde resumo e lista, e sai pelo botão e pelo Esc", async () => {
    renderPage();
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    await screen.findByTestId("fluxo-resultados");
    const editor = screen.getByTestId("fluxo-editor");
    expect(editor).toHaveAttribute("data-tela-cheia", "false");

    fireEvent.click(screen.getByRole("button", { name: /^Tela cheia/ }));
    expect(editor).toHaveAttribute("data-tela-cheia", "true");
    expect(screen.queryByTestId("fluxo-resultados")).toBeNull();
    expect(screen.queryByTestId("fluxo-cartao")).toBeNull();
    expect(document.body.style.overflow).toBe("hidden");
    // Sem nó selecionado, o painel de detalhes não aparece.
    expect(screen.queryByTestId("fluxo-painel")).toBeNull();

    fireEvent.click(screen.getByRole("button", { name: "Sair da tela cheia" }));
    expect(editor).toHaveAttribute("data-tela-cheia", "false");
    expect(screen.getByTestId("fluxo-resultados")).toBeInTheDocument();
    expect(document.body.style.overflow).not.toBe("hidden");

    fireEvent.click(screen.getByRole("button", { name: /^Tela cheia/ }));
    expect(editor).toHaveAttribute("data-tela-cheia", "true");
    fireEvent.keyDown(window, { key: "Escape" });
    expect(editor).toHaveAttribute("data-tela-cheia", "false");
  });

  it("abre só visualizando; as ferramentas de criação aparecem no modo criação", async () => {
    renderPage();
    await waitFor(() => expect(screen.getAllByTestId("fluxo-no").length).toBeGreaterThan(10));
    expect(screen.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "visualizacao");
    expect(screen.getByTestId("fluxo-seletor")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: /Publicar/ })).toBeNull();
    expect(screen.queryByRole("button", { name: /Salvar rascunho/ })).toBeNull();
    expect(screen.queryByRole("button", { name: "Desfazer" })).toBeNull();
    expect(screen.queryByRole("button", { name: /Novo Flow/ })).toBeNull();
    expect(screen.getByRole("button", { name: /^Simular$/ })).toBeInTheDocument();

    fireEvent.click(screen.getByTestId("fluxo-modo-criacao"));
    await waitFor(() =>
      expect(screen.getByTestId("fluxo-canvas")).toHaveAttribute("data-modo", "edicao"),
    );
    expect(screen.getByRole("button", { name: /Publicar/ })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Salvar rascunho/ })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: /Novo Flow/ })).toBeInTheDocument();
    expect(screen.getByTestId("fluxo-modo-criacao")).toHaveTextContent("Sair do modo criação");
  });

  it("fluxo completo mostra os Flows de sistema em sequência, só leitura", async () => {
    renderPage("/fluxos?visao=completo");
    const jornada = await screen.findByTestId("fluxo-jornada-completa");
    await waitFor(() =>
      expect(within(jornada).getAllByTestId("fluxo-jornada-etapa").length).toBeGreaterThan(0),
    );
    for (const canvas of within(jornada).getAllByTestId("fluxo-canvas")) {
      expect(canvas).toHaveAttribute("data-modo", "visualizacao");
    }
    expect(screen.queryByTestId("fluxo-editor")).toBeNull();
    fireEvent.click(screen.getByTestId("fluxo-jornada-alternar"));
    expect(await screen.findByTestId("fluxo-editor")).toBeInTheDocument();
  });
});
