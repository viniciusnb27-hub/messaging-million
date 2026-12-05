import { describe, expect, it, vi } from "vitest";
import {
  paraFormatoBanco,
  previaDaMensagem,
  trechosWhatsapp,
  variaveisDesconhecidas,
} from "@/lib/eva/fluxos/mensagem";
import {
  ErroValidacao,
  minutosDaEspera,
  salvarNo,
  type ClienteRpc,
} from "@/lib/eva/fluxos/persistencia";
import type { FlowGraph } from "@/lib/eva/fluxos/tipos-no";
import { validarNo } from "@/lib/eva/fluxos/validacao";

describe("validação em português", () => {
  it("espera mínima de 1 hora", () => {
    expect(validarNo("espera", { horas: 0 }).horas).toMatch(/mínima/);
    expect(validarNo("espera", {}).horas).toMatch(/quanto tempo/);
    expect(validarNo("espera", { horas: 2 })).toEqual({});
  });
  it("follow-up no máximo 7 dias e régua dentro do limite", () => {
    const b = { kind: "followup_passo", lista: "lead", indice: 0 };
    expect(validarNo("espera", { horas: 200, binding: b }).horas).toMatch(/7 dias/);
    const r = { kind: "regua_dias", campo: "suspend_after_days" };
    expect(validarNo("espera", { dias: 61, binding: r }).dias).toBeTruthy();
    expect(validarNo("espera", { dias: 10, binding: r })).toEqual({});
  });
  it("mensagem obrigatória e variável desconhecida", () => {
    expect(validarNo("mensagem", {}).texto).toMatch(/Escreva a mensagem/);
    expect(validarNo("mensagem", { texto: "Oi {nome}, sua {coisa}" }).texto).toMatch(/coisa/);
    expect(validarNo("mensagem", { texto: "Oi {nome}!" })).toEqual({});
    expect(validarNo("mensagem", { template_key: "dunning.D0" })).toEqual({});
    expect(validarNo("mensagem", { texto: "Oi" }).texto).toMatch(/pelo menos/);
    expect(validarNo("mensagem", { texto: "Olá pessoal", canal: "email", voz: true }).voz).toMatch(
      /WhatsApp/,
    );
  });
  it("gatilho, agente, etapa, financeiro, humano, fim", () => {
    expect(validarNo("gatilho", {}).event).toBeTruthy();
    expect(validarNo("gatilho", { event: "sem_resposta_horas", params: {} }).params).toBeTruthy();
    expect(validarNo("gatilho", { event: "sem_resposta_horas", params: { horas: 2 } })).toEqual({});
    expect(validarNo("agente", {}).agent_id).toBeTruthy();
    // Modo EVA: não pede agente fixo, mas exige o papel.
    expect(validarNo("agente", { modo: "eva" }).papel).toBeTruthy();
    expect(validarNo("agente", { modo: "eva", papel: "venda" })).toEqual({});
    expect(validarNo("etapa_crm", {}).funnel_key).toBeTruthy();
    expect(validarNo("financeiro", {}).acao).toBeTruthy();
    expect(validarNo("humano", {}).fila).toBeTruthy();
    expect(validarNo("fim", {}).resultado).toBeTruthy();
  });
  it("condição exige valor, exceto sim/não", () => {
    expect(
      validarNo("condicao", { campo: "vidas", operador: "maior_igual", valor: "" }).valor,
    ).toBeTruthy();
    expect(validarNo("condicao", { campo: "pagou", operador: "igual", valor: "sim" })).toEqual({});
  });
  it("vendedor: critério, destino, prazo e ação", () => {
    const vazio = validarNo("vendedor", {});
    expect(vazio.criterios).toBeTruthy();
    expect(vazio.fila).toBeTruthy();
    expect(vazio.sla_horas).toBeTruthy();
    expect(vazio.sla_acao).toBeTruthy();
    expect(
      validarNo("vendedor", {
        criterios: { b2b_5_mais: true, link_nao_pago_horas: 48 },
        vendedor: "u1",
        sla_horas: 4,
        sla_acao: "diretoria",
      }),
    ).toEqual({});
    expect(
      validarNo("vendedor", {
        criterios: { objecao_voltas: 20 },
        fila: "x",
        sla_horas: 4,
        sla_acao: "volta_eva",
      }).objecao_voltas,
    ).toBeTruthy();
  });
});

describe("mensagem", () => {
  it("troca variáveis por exemplo e aceita os dois formatos", () => {
    expect(previaDaMensagem("Oi {nome}, {{produto}}", { nome: "Bia" })).toBe("Oi Bia, MobiMedical");
    expect(previaDaMensagem("Oi {desconhecida}")).toBe("Oi {desconhecida}");
    expect(paraFormatoBanco("Oi {nome} e {{link}}")).toBe("Oi {{nome}} e {{link}}");
    expect(variaveisDesconhecidas("{nome} {xpto} {{link}}")).toEqual(["xpto"]);
  });
  it("marcação do WhatsApp", () => {
    expect(trechosWhatsapp("Oi *Ana*, _tudo_ bem?")).toEqual([
      { texto: "Oi " },
      { texto: "Ana", estilo: "negrito" },
      { texto: ", " },
      { texto: "tudo", estilo: "italico" },
      { texto: " bem?" },
    ]);
  });
});

const grafo = (
  config: Record<string, unknown>,
  tipo: "espera" | "mensagem" = "espera",
): FlowGraph => ({
  nodes: [{ id: "n1", type: tipo, label: "Passo", position: { x: 0, y: 0 }, config }],
  edges: [],
});

function clienteFalso(respostas: Record<string, unknown> = {}) {
  const chamadas: Array<{ fn: string; args: Record<string, unknown> }> = [];
  const cliente: ClienteRpc = {
    rpc: vi.fn(async (fn: string, args: Record<string, unknown> = {}) => {
      chamadas.push({ fn, args });
      return { data: respostas[fn] ?? { ok: true }, error: null };
    }),
  };
  return { cliente, chamadas };
}

describe("salvarNo", () => {
  it("minutos da espera", () => {
    expect(minutosDaEspera({ horas: 2 })).toBe(120);
    expect(minutosDaEspera({ dias: 1 })).toBe(1440);
  });
  it("CUSTOM só grava o rascunho do fluxo", async () => {
    const { cliente, chamadas } = clienteFalso();
    const r = await salvarNo({
      cliente,
      empresaId: "e1",
      flowId: "f1",
      kind: "CUSTOM",
      graph: grafo({ horas: 1 }),
      nodeId: "n1",
      config: { horas: 5 },
    });
    expect(chamadas.map((c) => c.fn)).toEqual(["eva_flow_save_draft"]);
    expect(r.graph.nodes[0].config).toEqual({ horas: 5 });
    expect(r.gravouConfigReal).toBe(false);
  });
  it("SISTEMA grava a hora do follow-up na configuração real e registra a versão", async () => {
    const { cliente, chamadas } = clienteFalso({
      eva_followup_steps_get: {
        leadStepsMinutes: [60, 1440, 4320],
        proposalStepsMinutes: [1440, 4320],
      },
    });
    const binding = { kind: "followup_passo", lista: "lead", indice: 1 };
    const r = await salvarNo({
      cliente,
      empresaId: "e1",
      flowId: "f1",
      kind: "SISTEMA",
      graph: grafo({ horas: 24, binding }),
      nodeId: "n1",
      config: { horas: 12, binding },
    });
    expect(chamadas.map((c) => c.fn)).toEqual([
      "eva_followup_steps_get",
      "eva_followup_steps_set",
      "eva_flow_save_draft",
    ]);
    expect(chamadas[1].args).toMatchObject({
      p_empresa: "e1",
      p_lead_minutes: [60, 720, 4320],
      p_proposal_minutes: null,
    });
    expect(r.gravouConfigReal).toBe(true);
  });
  it("SISTEMA grava dias da régua e texto de cobrança no formato do banco", async () => {
    const a = clienteFalso();
    const b1 = { kind: "regua_dias", campo: "suspend_after_days" };
    await salvarNo({
      cliente: a.cliente,
      empresaId: "e1",
      flowId: "f1",
      kind: "SISTEMA",
      graph: grafo({ binding: b1, dias: 5 }),
      nodeId: "n1",
      config: { dias: 10, binding: b1 },
    });
    expect(a.chamadas[0]).toEqual({
      fn: "eva_billing_dunning_rules_set",
      args: { p_empresa: "e1", p_suspend_after_days: 10, p_warn_days_before: null },
    });
    const b = clienteFalso();
    const b2 = { kind: "regua_texto", template_key: "dunning.D0" };
    await salvarNo({
      cliente: b.cliente,
      empresaId: "e1",
      flowId: "f1",
      kind: "SISTEMA",
      graph: grafo({ binding: b2 }, "mensagem"),
      nodeId: "n1",
      config: { texto: "Oi {nome}, pague: {link}", binding: b2 },
    });
    expect(b.chamadas[0].fn).toBe("eva_billing_template_upsert");
    expect(b.chamadas[0].args.p_body).toBe("Oi {{nome}}, pague: {{link}}");
  });
  it("não grava nada quando a validação falha", async () => {
    const { cliente, chamadas } = clienteFalso();
    await expect(
      salvarNo({
        cliente,
        empresaId: "e1",
        flowId: "f1",
        kind: "CUSTOM",
        graph: grafo({}),
        nodeId: "n1",
        config: { horas: 0 },
      }),
    ).rejects.toBeInstanceOf(ErroValidacao);
    expect(chamadas).toHaveLength(0);
  });
  it("erro do banco vira texto em português", async () => {
    const cliente: ClienteRpc = {
      rpc: async () => ({ data: null, error: { message: "patient_principal_access_denied" } }),
    };
    await expect(
      salvarNo({
        cliente,
        empresaId: "e1",
        flowId: "f1",
        kind: "CUSTOM",
        graph: grafo({}),
        nodeId: "n1",
        config: { horas: 2 },
      }),
    ).rejects.toThrow(/Diretoria/);
  });
});
