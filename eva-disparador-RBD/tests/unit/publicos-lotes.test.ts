import fs from "node:fs";
import path from "node:path";
import { describe, expect, it, vi } from "vitest";
import {
  CIDADE_PADRAO,
  cidadeDoContato,
  composeOpening,
  renderOpening,
  substituteVariables,
} from "../../supabase/functions/_shared/blastCompliance";

vi.mock("@/integrations/supabase/rpc", () => ({
  evaRpc: vi.fn().mockResolvedValue({ data: { contacts: 1, archived: false }, error: null }),
}));

import {
  LOTE_TAMANHO,
  LOTE_TAMANHO_PUBLICOS,
  fillLote,
  loteAgenteLabel,
  loteTamanhoDe,
} from "@/lib/eva/campaigns/campanhas-lotes";

const read = (rel: string) => fs.readFileSync(path.resolve(__dirname, "../..", rel), "utf8");

describe("{{cidade}} na abertura", () => {
  it("troca pela cidade do contato e cai em 'sua região' sem valor", () => {
    expect(substituteVariables("Oi, vi sua loja em {{cidade}}", { cidade: " Curitiba " })).toBe(
      "Oi, vi sua loja em Curitiba",
    );
    expect(substituteVariables("em {{cidade}}", {})).toBe(`em ${CIDADE_PADRAO}`);
    expect(substituteVariables("em {{cidade}}", { cidade: "  " })).toBe("em sua região");
  });

  it("lê cidade, municipio ou city do metadata", () => {
    expect(cidadeDoContato({ municipio: "Lapa" })).toBe("Lapa");
    expect(cidadeDoContato({ city: "Joinville" })).toBe("Joinville");
    expect(cidadeDoContato({ cidade: "", municipio: "Colombo" })).toBe("Colombo");
    expect(cidadeDoContato(null)).toBeNull();
  });

  it("a saída (opt-out) continua sendo acrescentada e a cidade entra no texto final", () => {
    const rendered = renderOpening({
      templates: ["Olá! Aqui é a {{nome_agente}}, da {{empresa}}. Atendemos {{cidade}}."],
      context: { agentName: "Eva", companyName: "Yatta", cidade: "Curitiba" },
      random: () => 0,
    });
    expect(rendered?.text).toContain("Atendemos Curitiba.");
    expect(rendered?.text).toBe(
      composeOpening("Olá! Aqui é a Eva, da Yatta. Atendemos Curitiba.", {
        agentName: "Eva",
        companyName: "Yatta",
      }).text,
    );
  });
});

describe("teto do lote com públicos", () => {
  it("1.000 com a flag, 5.000 sem, e nunca acima de 5.000", () => {
    expect(loteTamanhoDe({ publicosEnabled: true })).toBe(LOTE_TAMANHO_PUBLICOS);
    expect(loteTamanhoDe({ publicosEnabled: false })).toBe(LOTE_TAMANHO);
    expect(loteTamanhoDe(undefined)).toBe(LOTE_TAMANHO);
    expect(loteTamanhoDe({ loteTamanho: 1000 })).toBe(1000);
    expect(loteTamanhoDe({ loteTamanho: 9999 })).toBe(LOTE_TAMANHO);
  });

  it("fillLote para no teto de 1.000", async () => {
    const importFn = vi.fn().mockResolvedValue({ inserted: 1000, exhausted: false });
    const result = await fillLote(
      { id: "l1", uf: "PR", cidade: "Curitiba", segmento: "mei" },
      { importAudience: importFn, tamanho: 1000 },
    );
    expect(result.inserted).toBe(1000);
    expect(importFn).toHaveBeenCalledTimes(1);
  });

  it("mostra público e agente do lote", () => {
    expect(loteAgenteLabel({ publicoNome: "Restaurantes", agentName: "Luna" })).toBe(
      "Público Restaurantes · agente Luna",
    );
    expect(loteAgenteLabel({ agentName: "Luna" })).toBe("Agente Luna");
    expect(loteAgenteLabel({})).toBe("");
  });
});

describe("contrato do processador e da migration de lotes", () => {
  const processor = read("supabase/functions/blast-processor/index.ts");
  const migration = read("supabase/migrations/20261118300000_eva_lotes_agente_por_publico.sql");

  it("a conversa da campanha grava campaign_id e blast_contact_id (insert e update)", () => {
    expect(
      processor.match(/campaign_id: campaign\.id,\s+blast_contact_id: contact\.id,/g)?.length,
    ).toBe(3);
    expect(processor).toContain("cidade: cidadeDoContato(contact.metadata)");
  });

  it("a migration só usa o público com a flag e mantém o clone como padrão", () => {
    expect(migration).toContain("eva_chips_flag(s.empresa_id, 'eva.agentes_publicos')");
    expect(migration).toContain("eva_agent_resolve(s.empresa_id, 'venda'");
    expect(migration).toContain("coalesce(v_agent, t.agent_id)");
    expect(migration).toContain("lote_publico_id");
  });
});
