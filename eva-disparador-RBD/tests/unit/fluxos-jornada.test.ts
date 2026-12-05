import { describe, expect, it } from "vitest";
import { etapaDaJornada, fluxosDaJornada, grafoVigente } from "@/lib/eva/fluxos/jornada";
import type { FluxoDetalhe, FluxoResumo } from "@/lib/eva/fluxos/types";

function resumo(id: string, name: string, kind: FluxoResumo["kind"] = "SISTEMA"): FluxoResumo {
  return {
    id,
    empresa_id: "e",
    product_key: null,
    name,
    kind,
    status: "PUBLICADO",
    current_version_id: null,
    created_by: null,
    created_at: "2026-10-30T00:00:00Z",
  };
}

describe("jornada completa", () => {
  it("ordena entrada, venda, cobrança e pós-venda pelo nome", () => {
    expect(etapaDaJornada("Entrada de leads")).toBe(0);
    expect(etapaDaJornada("Venda")).toBe(1);
    expect(etapaDaJornada("Cobrança")).toBe(2);
    expect(etapaDaJornada("Pós-venda")).toBe(3);
    expect(etapaDaJornada("Pos venda")).toBe(3);
    expect(etapaDaJornada("Outro")).toBe(4);
  });

  it("só entra Flow de sistema, na ordem da jornada", () => {
    const lista = [
      resumo("c", "Cobrança"),
      resumo("x", "Meu Flow", "CUSTOM"),
      resumo("p", "Pós-venda"),
      resumo("v", "Venda"),
      resumo("e", "Entrada de leads"),
    ];
    expect(fluxosDaJornada(lista).map((f) => f.id)).toEqual(["e", "v", "c", "p"]);
  });

  it("usa a versão publicada, senão a mais recente", () => {
    const g1 = { nodes: [], edges: [] };
    const g2 = { nodes: [], edges: [] };
    const detalhe: FluxoDetalhe = {
      flow: { ...resumo("f", "Venda"), current_version_id: "v1" },
      versions: [
        {
          id: "v2",
          flow_id: "f",
          version: 2,
          graph: g2,
          note: null,
          created_by: null,
          created_at: "",
        },
        {
          id: "v1",
          flow_id: "f",
          version: 1,
          graph: g1,
          note: null,
          created_by: null,
          created_at: "",
        },
      ],
    };
    expect(grafoVigente(detalhe)).toBe(g1);
    expect(grafoVigente({ ...detalhe, flow: { ...detalhe.flow, current_version_id: null } })).toBe(
      g2,
    );
    expect(grafoVigente(undefined)).toBeNull();
  });
});
