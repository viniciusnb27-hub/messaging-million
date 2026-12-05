import { readFileSync } from "node:fs";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { FluxoTesteNumero } from "@/components/eva/fluxos/FluxoTesteNumero";
import { executarTeste, numeroValido, salvarAntesDeTestar } from "@/lib/eva/fluxos/teste-numero";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";
import {
  FlowTestError,
  planFlowTest,
  runFlowTestAction,
  TEST_PREFIX,
  TEST_TOTAL_CAP_SECONDS,
  type FlowTestDeps,
  type FlowTestInput,
  type TestGraph,
} from "../../supabase/functions/_shared/flow-test";

afterEach(cleanup);

const TEXTO = "Oi, {{nome}}! Responda SAIR para parar.";
const grafo: TestGraph = {
  nodes: [
    { id: "gat", type: "gatilho", label: "Entrou", config: {} },
    { id: "m1", type: "mensagem", label: "Primeiro", config: { texto: TEXTO, canal: "whatsapp" } },
    { id: "w1", type: "espera", label: "1 dia", config: { dias: 1 } },
    { id: "p", type: "condicao", label: "Pagou?", config: {} },
    { id: "m2", type: "mensagem", label: "Segundo", config: { texto: TEXTO } },
    { id: "w2", type: "espera", label: "30 dias", config: { dias: 30 } },
    { id: "m3", type: "mensagem", label: "Terceiro", config: { texto: TEXTO } },
    { id: "fim", type: "fim", label: "Fim", config: {} },
    { id: "ganho", type: "fim", label: "Pagou", config: {} },
  ],
  edges: [
    { source: "gat", target: "m1" },
    { source: "m1", target: "w1" },
    { source: "w1", target: "p" },
    { source: "p", target: "ganho", condition: "sim" },
    { source: "p", target: "m2", condition: "nao" },
    { source: "m2", target: "w2" },
    { source: "w2", target: "m3" },
    { source: "m3", target: "fim" },
  ],
};

function deps(lista: string[]) {
  const enviados: { destino: string; texto: string; chave: string }[] = [];
  const acessos: string[] = [];
  const d: FlowTestDeps<{ id: string }> = {
    destinationInTestList: async (_e, destino) => {
      acessos.push("lista");
      return lista.includes(destino);
    },
    loadDevice: async () => {
      acessos.push("aparelho");
      return { id: "dev" };
    },
    deliver: async (_dev, destino, texto, chave) => {
      enviados.push({ destino, texto, chave });
    },
  };
  return { d, enviados, acessos };
}
const entrada = (extra: Partial<FlowTestInput> = {}): FlowTestInput => ({
  action: "send",
  empresaId: "emp",
  flowId: "flow",
  destination: "5541999990001",
  nodeId: "m1",
  testId: "11111111-1111-4111-8111-111111111111",
  graph: grafo,
  ...extra,
});

describe("Teste no meu WhatsApp: plano", () => {
  it("1 dia vira 1 minuto", () => {
    const curto: TestGraph = {
      nodes: grafo.nodes.filter((n) => !["w2", "m3"].includes(n.id)),
      edges: [
        ...grafo.edges.filter((e) => !["w2", "m3"].includes(e.source)),
        { source: "m2", target: "fim" },
      ],
    };
    const plano = planFlowTest(curto);
    expect(plano.steps.map((s) => s.nodeId)).toEqual(["m1", "m2"]);
    expect(plano.steps[1].realWaitMinutes).toBe(1440);
    expect(plano.steps[1].delaySeconds).toBe(60);
    expect(plano.shortened).toBe(false);
  });

  it("espera de 31 dias no total não passa de 10 minutos, mantendo a ordem", () => {
    const plano = planFlowTest(grafo);
    expect(plano.steps.map((s) => s.nodeId)).toEqual(["m1", "m2", "m3"]);
    expect(plano.shortened).toBe(true);
    expect(plano.totalSeconds).toBeLessThanOrEqual(TEST_TOTAL_CAP_SECONDS);
    const atrasos = plano.steps.map((s) => s.delaySeconds);
    expect([...atrasos].sort((x, y) => x - y)).toEqual(atrasos);
  });

  it("usa lead fictício e marca a mensagem como teste", () => {
    const [m1] = planFlowTest(grafo).steps;
    expect(m1.text.startsWith(TEST_PREFIX)).toBe(true);
    expect(m1.text).toContain("Cliente Teste");
    expect(m1.text).not.toContain("{{");
  });
});

describe("Teste no meu WhatsApp: trava de destino", () => {
  it("número fora da lista: nada é enviado e o aparelho nem é consultado", async () => {
    const { d, enviados, acessos } = deps(["5541999990001"]);
    await expect(
      runFlowTestAction(d, entrada({ destination: "5541988887777" })),
    ).rejects.toMatchObject({ code: "destination_not_in_test_list", status: 403 });
    await expect(
      runFlowTestAction(d, entrada({ action: "plan", destination: "5541988887777" })),
    ).rejects.toBeInstanceOf(FlowTestError);
    expect(enviados).toHaveLength(0);
    expect(acessos).toEqual(["lista", "lista"]);
  });

  it("número da lista: envia só aquele passo, para aquele número, com chave idempotente", async () => {
    const { d, enviados } = deps(["5541999990001"]);
    const r = await runFlowTestAction(d, entrada());
    expect(r.sent).toBe(true);
    expect(enviados).toHaveLength(1);
    expect(enviados[0].destino).toBe("5541999990001");
    expect(enviados[0].texto.startsWith(TEST_PREFIX)).toBe(true);
    expect(enviados[0].chave).toBe("flowtest:11111111-1111-4111-8111-111111111111:m1");
  });

  it("passo sem mensagem de WhatsApp não envia nada", async () => {
    const { d, enviados } = deps(["5541999990001"]);
    await expect(runFlowTestAction(d, entrada({ nodeId: "w1" }))).rejects.toMatchObject({
      code: "test_step_not_found",
    });
    expect(enviados).toHaveLength(0);
  });

  it("plano não envia", async () => {
    const { d, enviados } = deps(["5541999990001"]);
    const r = await runFlowTestAction(d, entrada({ action: "plan" }));
    expect(r.sent).toBe(false);
    expect(enviados).toHaveLength(0);
  });
});

describe("Teste no meu WhatsApp: só o Flow salvo (F52-S)", () => {
  it("node_id que não existe no grafo salvo é recusado e nada sai", async () => {
    const { d, enviados, acessos } = deps(["5541999990001"]);
    for (const action of ["send", "plan"] as const) {
      await expect(
        runFlowTestAction(d, entrada({ action, nodeId: "caixa-nova-nao-salva" })),
      ).rejects.toMatchObject({ status: 409, code: "test_node_not_saved" });
    }
    expect(enviados).toHaveLength(0);
    expect(acessos).not.toContain("aparelho");
  });

  it("a edge recusa node_id fora do grafo salvo antes de rodar o teste", () => {
    const fonte = readFileSync("supabase/functions/eva-flow-test/index.ts", "utf8");
    const check = fonte.indexOf('"test_node_not_saved"');
    expect(check).toBeGreaterThan(fonte.indexOf("savedGraph"));
    expect(check).toBeLessThan(fonte.indexOf("runFlowTestAction("));
  });

  it("com mudança não salva, salva o rascunho antes de testar; se falhar, não abre o teste", async () => {
    const salvar = vi.fn(async () => ({ id: "v2" }));
    expect(await salvarAntesDeTestar({ alterado: false, salvar })).toBe(true);
    expect(salvar).not.toHaveBeenCalled();
    expect(await salvarAntesDeTestar({ alterado: true, salvar })).toBe(true);
    expect(salvar).toHaveBeenCalledTimes(1);
    const falha = vi.fn(async () => null);
    expect(await salvarAntesDeTestar({ alterado: true, salvar: falha })).toBe(false);
  });

  it("a tela usa salvarAntesDeTestar no botão Testar no meu WhatsApp", () => {
    const tela = readFileSync("src/pages/v11/FluxosV11Page.tsx", "utf8");
    expect(tela).toContain("salvarAntesDeTestar({ alterado: dirty, salvar })");
    expect(tela).toContain("onClick={() => void abrirTeste()}");
  });
});

describe("Teste no meu WhatsApp: a edge não mexe em lead real", () => {
  const fonte = readFileSync("supabase/functions/eva-flow-test/index.ts", "utf8");
  const puro = readFileSync("supabase/functions/_shared/flow-test.ts", "utf8");

  it("só lê eva_flows, aparelhos e vínculos; nunca grava nem toca lead, etapa, cobrança ou métrica", () => {
    expect(fonte).not.toMatch(/\.(insert|update|upsert|delete)\(/);
    const tabelas = [...fonte.matchAll(/\.from\("([a-z_]+)"\)/g)].map((m) => m[1]).sort();
    expect([...new Set(tabelas)]).toEqual([
      "crm_empresa_members",
      "device_empresa_assignments",
      "devices",
      "eva_flow_versions",
      "eva_flows",
      "eva_identity_profiles",
    ]);
    const rpcs = [...fonte.matchAll(/\.rpc\(\s*"([a-z_]+)"/g)].map((m) => m[1]);
    expect(rpcs).toEqual(["eva_admin_feature_flag_status", "eva_flow_test_destination_ok"]);
    for (const proibido of [
      "crm_leads",
      "eva_flow_runs",
      "eva_flow_run_steps",
      "pipeline_stages",
      "asaas",
      "eva_finance",
    ]) {
      expect(fonte).not.toContain(proibido);
      expect(puro).not.toContain(proibido);
    }
    // O envio sempre pela faixa transacional, sem conversa nem agente: nada vira mensagem de lead.
    expect(fonte).toContain("conversationId: null");
    expect(fonte).toContain('transactional: { reason: "flow_crm", origin: "flow" }');
  });

  it("confere a flag eva.flow_teste_numero e usa o grafo salvo, nunca o do navegador", () => {
    expect(fonte).toContain('"eva.flow_teste_numero"');
    const check = fonte.indexOf("flowTesteNumeroFlagOn(flagStatus)");
    expect(check).toBeGreaterThan(-1);
    expect(check).toBeLessThan(fonte.indexOf("runFlowTestAction("));
    expect(fonte).toContain("graph: savedGraph as unknown as TestGraph");
    expect(fonte).not.toContain("graph: input.graph");
  });
});

describe("Teste no meu WhatsApp: tela", () => {
  const grafoTela = { nodes: grafo.nodes, edges: grafo.edges } as unknown as FluxoGraph;

  it("o número precisa ter DDD e a validação aceita só 10 a 15 dígitos", () => {
    expect(numeroValido("41 99999-0001")).toBe(true);
    expect(numeroValido("999")).toBe(false);
  });

  it("executa o plano na ordem, esperando o tempo encurtado, e para ao cancelar", async () => {
    const chamadas: string[] = [];
    const esperas: number[] = [];
    let cancelado = false;
    const plano = planFlowTest(grafo);
    await executarTeste({
      chamar: async (i) => {
        chamadas.push(i.action === "send" ? `send:${i.nodeId}` : "plan");
        return { plan: plano, sent: i.action === "send" };
      },
      base: {
        empresaId: "e",
        flowId: "f",
        destination: "5541999990001",
        testId: "t",
        graph: grafoTela,
      },
      esperar: async (s) => {
        esperas.push(s);
      },
      cancelado: () => cancelado,
      aoAndar: (a) => {
        if (a.enviados.length === 1) cancelado = true;
      },
    });
    expect(chamadas).toEqual(["plan", "send:m1"]);
    expect(esperas.every((s) => s <= TEST_TOTAL_CAP_SECONDS)).toBe(true);
  });

  it("envia as três mensagens e mostra o teste concluído", async () => {
    const chamar = vi.fn(async (i: { action: string }) => ({
      plan: planFlowTest(grafo),
      sent: i.action === "send",
    }));
    render(
      <FluxoTesteNumero
        open
        onOpenChange={() => undefined}
        empresaId="emp"
        flowId="flow"
        graph={grafoTela}
        chamar={chamar as never}
        esperar={async () => undefined}
      />,
    );
    expect(screen.getByTestId("fluxo-teste-iniciar")).toBeDisabled();
    fireEvent.change(screen.getByLabelText(/Seu número de teste/), {
      target: { value: "41 99999-0001" },
    });
    fireEvent.click(screen.getByTestId("fluxo-teste-iniciar"));
    await waitFor(() => expect(screen.getByTestId("fluxo-teste-concluido")).toBeInTheDocument());
    const envios = chamar.mock.calls.filter(([i]) => i.action === "send");
    expect(envios).toHaveLength(3);
    expect(chamar.mock.calls[0][0]).toMatchObject({ destination: "41999990001" });
  });

  it("mostra a recusa do servidor e não marca como concluído", async () => {
    const chamar = vi.fn(async () => {
      throw new Error("Este número não está na lista de destinos de teste da empresa.");
    });
    render(
      <FluxoTesteNumero
        open
        onOpenChange={() => undefined}
        empresaId="emp"
        flowId="flow"
        graph={grafoTela}
        chamar={chamar as never}
        esperar={async () => undefined}
      />,
    );
    fireEvent.change(screen.getByLabelText(/Seu número de teste/), {
      target: { value: "41988887777" },
    });
    fireEvent.click(screen.getByTestId("fluxo-teste-iniciar"));
    await waitFor(() => expect(screen.getByTestId("fluxo-teste-erro")).toBeInTheDocument());
    expect(screen.queryByTestId("fluxo-teste-concluido")).toBeNull();
  });
});
