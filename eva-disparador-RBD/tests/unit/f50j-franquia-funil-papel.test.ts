import { describe, expect, it } from "vitest";
import type { Lead, Stage } from "@/components/crm/types";
import type { LeadProfile } from "@/lib/eva/funnel-phases";
import { nomeDeCadastro, nomeDeExibicaoDoLead } from "@/lib/eva/lead-display-name";
import {
  META_VENDEDOR_PADRAO_CENTS,
  agruparTabelaDePrecos,
  aplicarTelasUnificadasNoMenu,
  metaDaFranquiaCents,
  metaDoVendedorCents,
  nomeComercialDoPlano,
  percentualDaMeta,
} from "@/lib/eva/franquia-telas";
import {
  chaveDaEtapa,
  contarSemResposta,
  etapaDeDestinoDoArraste,
  leadsPorColunaVendedor,
  montarColunasVendedor,
  semRespostaDoVendedor,
} from "@/lib/eva/funil-por-papel";

const KEYS = [
  "NOVO_LEAD",
  "EM_CONTATO",
  "QUALIFICADO",
  "DEGUSTACAO",
  "DEGUSTACAO_REALIZADA",
  "PROPOSTA",
  "AGUARDANDO_PAGAMENTO",
  "CLIENTE_ATIVO",
  "CORTESIA",
  "EM_ATRASO",
  "SUSPENSO",
  "CANCELADO",
  "PERDIDO",
];
// Nomes exibidos propositalmente diferentes: o mapeamento é pela chave, não pelo nome.
const stages: Stage[] = KEYS.map((key, index) => ({
  id: `s-${key}`,
  pipeline_id: "p1",
  name: `Nome livre ${index}`,
  position: index,
  color: "slate",
  funnel_key: key,
}));
const stageById = new Map(stages.map((stage) => [stage.id, stage]));

const NOW = Date.parse("2026-10-29T12:00:00Z");
const lead = (id: string, key: string, seller: string | null, updatedAt = "2026-10-28T12:00:00Z") =>
  ({
    id,
    stage_id: `s-${key}`,
    assigned_seller_id: seller,
    updated_at: updatedAt,
  }) as unknown as Lead;

describe("funil por papel: colunas do vendedor", () => {
  it("monta 5 colunas pelas chaves, mesmo com nomes diferentes", () => {
    const colunas = montarColunasVendedor(stages);
    expect(colunas.map((c) => c.coluna.id)).toEqual([
      "novos",
      "atendimento",
      "proposta",
      "pagamento",
      "fechado",
    ]);
    expect(colunas[0].stageIds).toEqual(["s-NOVO_LEAD", "s-EM_CONTATO", "s-QUALIFICADO"]);
    expect(colunas[1].stageIds).toEqual(["s-DEGUSTACAO", "s-DEGUSTACAO_REALIZADA"]);
    expect(colunas[4].stageIds).toEqual(["s-CLIENTE_ATIVO", "s-PERDIDO"]);
  });

  it("aceita os slugs alternativos e ignora etapa arquivada", () => {
    expect(chaveDaEtapa({ funnel_key: "Degustação liberada" })).toBe("DEGUSTACAO");
    expect(chaveDaEtapa({ funnel_key: "AGUARDANDO_PAGAMENTO_INICIAL" })).toBe(
      "AGUARDANDO_PAGAMENTO",
    );
    const colunas = montarColunasVendedor([
      { id: "a", funnel_key: "PROPOSTA", archived_at: "2026-10-01T00:00:00Z" },
    ]);
    expect(colunas).toHaveLength(0);
  });

  it("arrastar para a coluna agrupada leva à 1ª etapa dela", () => {
    const colunas = montarColunasVendedor(stages);
    expect(etapaDeDestinoDoArraste("col:novos", colunas)).toBe("s-NOVO_LEAD");
    expect(etapaDeDestinoDoArraste("col:atendimento", colunas)).toBe("s-DEGUSTACAO");
    expect(etapaDeDestinoDoArraste("s-PROPOSTA", colunas)).toBe("s-PROPOSTA");
    expect(etapaDeDestinoDoArraste("col:inexistente", colunas)).toBeNull();
  });

  it("só os leads dele; esconde Cortesia, Em atraso, Suspenso e Cancelado; Fechado respeita 30 dias", () => {
    const leads = [
      lead("1", "NOVO_LEAD", "eu"),
      lead("2", "QUALIFICADO", "eu"),
      lead("3", "DEGUSTACAO_REALIZADA", "eu"),
      lead("4", "PROPOSTA", "outro"),
      lead("5", "CORTESIA", "eu"),
      lead("6", "EM_ATRASO", "eu"),
      lead("7", "SUSPENSO", "eu"),
      lead("8", "CANCELADO", "eu"),
      lead("9", "PERDIDO", "eu", "2026-10-20T00:00:00Z"),
      lead("10", "PERDIDO", "eu", "2026-08-01T00:00:00Z"),
      lead("11", "CLIENTE_ATIVO", "eu", "2026-10-01T00:00:00Z"),
      lead("12", "AGUARDANDO_PAGAMENTO", "eu"),
      lead("13", "NOVO_LEAD", null),
    ].map((item) => ({ lead: item }));
    const porColuna = leadsPorColunaVendedor(leads, stageById, "eu", NOW);
    const ids = (coluna: string) =>
      (porColuna.get(coluna as never) ?? []).map((item) => item.lead.id);
    expect(ids("novos")).toEqual(["1", "2"]);
    expect(ids("atendimento")).toEqual(["3"]);
    expect(ids("proposta")).toEqual([]);
    expect(ids("pagamento")).toEqual(["12"]);
    expect(ids("fechado")).toEqual(["9", "11"]);
  });

  it("usa a data da etapa do perfil quando existe", () => {
    const profile = { stageSince: "2026-06-01T00:00:00Z" } as LeadProfile;
    const porColuna = leadsPorColunaVendedor(
      [{ lead: lead("1", "CLIENTE_ATIVO", "eu"), profile }],
      stageById,
      "eu",
      NOW,
    );
    expect(porColuna.get("fechado")).toBeUndefined();
  });
});

describe("funil por papel: sem resposta do vendedor", () => {
  const vencido = { overdue: true } as LeadProfile;
  const noPrazo = { overdue: false } as LeadProfile;

  it("conta só lead com vendedor, prazo vencido e etapa em aberto", () => {
    expect(semRespostaDoVendedor(lead("1", "PROPOSTA", "v1"), vencido, stageById, NOW)).toBe(true);
    expect(semRespostaDoVendedor(lead("2", "PROPOSTA", "v1"), noPrazo, stageById, NOW)).toBe(false);
    expect(semRespostaDoVendedor(lead("3", "PROPOSTA", null), vencido, stageById, NOW)).toBe(false);
    expect(semRespostaDoVendedor(lead("4", "PERDIDO", "v1"), vencido, stageById, NOW)).toBe(false);
    expect(semRespostaDoVendedor(lead("5", "CLIENTE_ATIVO", "v1"), vencido, stageById, NOW)).toBe(
      false,
    );
    expect(
      contarSemResposta(
        [
          { lead: lead("1", "PROPOSTA", "v1"), profile: vencido },
          { lead: lead("2", "NOVO_LEAD", "v2"), profile: vencido },
          { lead: lead("3", "NOVO_LEAD", "v2"), profile: noPrazo },
        ],
        stageById,
        NOW,
      ),
    ).toBe(2);
  });
});

describe("regra de meta da franquia", () => {
  it("vendedor sem meta definida tem R$ 5.000", () => {
    expect(META_VENDEDOR_PADRAO_CENTS).toBe(500_000);
    expect(metaDoVendedorCents(null)).toBe(500_000);
    expect(metaDoVendedorCents(0)).toBe(500_000);
    expect(metaDoVendedorCents(800_000)).toBe(800_000);
  });

  it("meta da franquia = vendedores ativos (com a supervisora) x R$ 5.000", () => {
    expect(metaDaFranquiaCents(4)).toBe(2_000_000);
    expect(metaDaFranquiaCents(0)).toBe(0);
    expect(metaDaFranquiaCents([{}, {}, { metaDefinidaCents: null }])).toBe(1_500_000);
    // meta individual definida pela gestão substitui o padrão só daquela pessoa
    expect(metaDaFranquiaCents([{ metaDefinidaCents: 1_000_000 }, {}])).toBe(1_500_000);
  });

  it("percentual é nulo sem meta", () => {
    expect(percentualDaMeta(250_000, 500_000)).toBe(50);
    expect(percentualDaMeta(100, 0)).toBeNull();
  });
});

describe("nome comercial do plano", () => {
  it("troca código interno por nome comercial", () => {
    expect(nomeComercialDoPlano("COMPANY_1")).toBe("Empresa 1 vida");
    expect(nomeComercialDoPlano("COMPANY_3")).toBe("Empresa 3 vidas");
    expect(nomeComercialDoPlano("FAMILY_PLUS_1")).toBe("Familiar + 1 pessoa");
    expect(nomeComercialDoPlano("FAMILY_PLUS_2")).toBe("Familiar + 2 pessoas");
    expect(nomeComercialDoPlano("DUAL")).toBe("Duplo");
    expect(nomeComercialDoPlano("COMPANY_9")).toBe("Empresa 9 vidas");
    expect(nomeComercialDoPlano("ALGO_NOVO")).toBe("Algo novo");
    expect(nomeComercialDoPlano(null)).toBe("Plano");
  });
});

describe("menu das telas unificadas da franquia", () => {
  it("tira BI e Aquisição, junta Comissão no Financeiro e Clientes na carteira do CRM", () => {
    const menu = aplicarTelasUnificadasNoMenu([
      { href: "/franquia/clientes", title: "Clientes" },
      { href: "/crm/clientes", title: "Clientes (CRM)" },
      { href: "/franquia/comissao", title: "Comissão" },
      { href: "/franquia/financeiro", title: "Financeiro" },
      { href: "/franquia/bi", title: "BI" },
      { href: "/crm/aquisicao", title: "Aquisição" },
      { href: "/franquia", title: "Minha Unidade" },
    ]);
    expect(menu.map((item) => item.href)).toEqual([
      "/crm/clientes",
      "/franquia/financeiro",
      "/franquia",
    ]);
  });
});
