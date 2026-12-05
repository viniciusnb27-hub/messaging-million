import { describe, expect, it } from "vitest";
import {
  agentLine,
  buildTree,
  cnaeLabel,
  flattenTree,
  parseCnaeInput,
  parsePublicosOverview,
  parseResolvePreview,
  publicoToJson,
  publicosErrorText,
} from "@/lib/eva/publicos";

const raw = {
  flag_enabled: true,
  publicos: [
    {
      id: "filho",
      nome: "Restaurantes MEI",
      papel: "venda",
      porte: "mei",
      cnae_prefixes: ["5611", "5320202"],
      parent_id: "pai",
      agent_id: null,
      resolved_agent_id: "ag1",
      resolved_agent_name: "Vendedora",
      herdado_de: "pai",
      ativo: true,
      ordem: 2,
    },
    {
      id: "pai",
      nome: "Comércio",
      papel: "venda",
      porte: "qualquer",
      cnae_prefixes: [],
      parent_id: null,
      agent_id: "ag1",
      agent_name: "Vendedora",
      agent_status: "active",
      resolved_agent_id: "ag1",
      resolved_agent_name: "Vendedora",
      ativo: true,
      ordem: 1,
    },
    { id: "", nome: "sem id" },
    { id: "x", papel: "estranho", porte: "gigante", nome: "Defaults" },
  ],
};

describe("publicos: leitura", () => {
  it("lê a visão geral e usa padrões seguros em campos estranhos", () => {
    const ov = parsePublicosOverview(raw);
    expect(ov.flagEnabled).toBe(true);
    expect(ov.publicos).toHaveLength(3);
    const x = ov.publicos.find((p) => p.id === "x");
    expect(x?.papel).toBe("venda");
    expect(x?.porte).toBe("qualquer");
    expect(parsePublicosOverview(undefined)).toEqual({ flagEnabled: false, publicos: [] });
  });

  it("monta a árvore com o filho abaixo do pai", () => {
    const rows = flattenTree(buildTree(parsePublicosOverview(raw).publicos));
    expect(rows.map((r) => [r.publico.id, r.depth])).toEqual([
      ["x", 0],
      ["pai", 0],
      ["filho", 1],
    ]);
  });

  it("mostra o agente próprio, 'herda de …' ou sem agente", () => {
    const { publicos } = parsePublicosOverview(raw);
    const byId = new Map(publicos.map((p) => [p.id, p]));
    expect(agentLine(byId.get("pai")!, byId)).toBe("Vendedora");
    expect(agentLine(byId.get("filho")!, byId)).toBe("herda de Comércio (Vendedora)");
    expect(agentLine(byId.get("x")!, byId)).toBe("Sem agente");
    expect(agentLine({ ...byId.get("pai")!, ativo: false }, byId)).toBe("Desligado");
  });

  it("não trava com ciclo vindo do banco", () => {
    const ciclo = parsePublicosOverview({
      publicos: [
        { id: "a", nome: "A", parent_id: "b" },
        { id: "b", nome: "B", parent_id: "a" },
      ],
    });
    expect(flattenTree(buildTree(ciclo.publicos))).toHaveLength(0);
  });
});

describe("publicos: entrada e erros", () => {
  it("limpa os CNAEs e monta o JSON da RPC", () => {
    expect(parseCnaeInput("56.11-x, 5320202; 5611 ")).toEqual(["5611", "5320202"]);
    expect(cnaeLabel([])).toBe("Todos os CNAEs");
    const json = publicoToJson({
      nome: "  Bar ",
      papel: "venda",
      porte: "mei",
      cnaePrefixes: ["5611"],
      parentId: null,
      agentId: "ag1",
      ativo: true,
      ordem: 0,
    });
    expect(json).toMatchObject({ nome: "Bar", cnae_prefixes: ["5611"], agent_id: "ag1" });
    expect(json).not.toHaveProperty("id");
  });

  it("lê o preview do roteador e traduz erros", () => {
    expect(parseResolvePreview({ source: "herdado", agent_id: "ag1" })).toMatchObject({
      source: "herdado",
      agentId: "ag1",
    });
    expect(parseResolvePreview({ source: "qualquer" }).source).toBe("nenhum");
    expect(publicosErrorText(new Error("publico_cycle"))).toMatch(/ciclo/);
    expect(publicosErrorText(new Error("x"))).toMatch(/Tente de novo/);
  });
});
