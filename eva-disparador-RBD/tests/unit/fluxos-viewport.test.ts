import { describe, expect, it } from "vitest";
import { COLUNAS_POR_LINHA, organizarAutomaticamente } from "@/lib/eva/fluxos/layout";
import { GRAFO_COBRANCA, GRAFO_VENDA } from "@/lib/eva/fluxos/sample-data";
import {
  CAIXA_ALTURA,
  CAIXA_LARGURA,
  ZOOM_LEGIVEL,
  ZOOM_MAX,
  ZOOM_MIN,
  alturaIdeal,
  areaVisivel,
  cabeNaTela,
  centralizarEm,
  encaixar,
  focarNoPasso,
  limitarZoom,
  limitesDosPassos,
  visaoInicial,
  vizinhoNaDirecao,
  zoomEmTorno,
  type Retangulo,
} from "@/lib/eva/fluxos/viewport";
import type { FluxoGraph } from "@/lib/eva/fluxos/types";

const caixa = (x: number, y: number): Retangulo => ({
  x,
  y,
  width: CAIXA_LARGURA,
  height: CAIXA_ALTURA,
});
const retangulosDe = (graph: FluxoGraph) =>
  graph.nodes.map((n) => ({ id: n.id, ...caixa(n.position.x, n.position.y) }));
const TELA = { width: 900, height: 600 };

describe("zoom e limites", () => {
  it("limita o zoom ao intervalo permitido", () => {
    expect(limitarZoom(0.01)).toBe(ZOOM_MIN);
    expect(limitarZoom(9)).toBe(ZOOM_MAX);
    expect(limitarZoom(1)).toBe(1);
    expect(limitarZoom(Number.NaN)).toBe(1);
  });

  it("envolve todos os passos e devolve null sem passos", () => {
    expect(limitesDosPassos([])).toBeNull();
    expect(limitesDosPassos([caixa(0, 0), caixa(300, 200)])).toEqual({
      x: 0,
      y: 0,
      width: 300 + CAIXA_LARGURA,
      height: 200 + CAIXA_ALTURA,
    });
  });

  it("zoom pelos botões mantém o centro da tela no mesmo ponto do mundo", () => {
    const antes = { x: 100, y: 50, zoom: 1 };
    const depois = zoomEmTorno(antes, TELA, 1.25);
    const mundo = (v: typeof antes) => ({
      x: (TELA.width / 2 - v.x) / v.zoom,
      y: (TELA.height / 2 - v.y) / v.zoom,
    });
    expect(depois.zoom).toBeCloseTo(1.25);
    expect(mundo(depois).x).toBeCloseTo(mundo(antes).x);
    expect(mundo(depois).y).toBeCloseTo(mundo(antes).y);
    expect(zoomEmTorno({ x: 0, y: 0, zoom: ZOOM_MAX }, TELA, 2).zoom).toBe(ZOOM_MAX);
  });
});

describe("encaixe e visão inicial", () => {
  it("encaixa e centraliza quando cabe numa escala legível", () => {
    const limites = limitesDosPassos([caixa(0, 0), caixa(300, 0)])!;
    const { visao, cabe } = encaixar(limites, TELA);
    expect(cabe).toBe(true);
    expect(visao.zoom).toBeLessThanOrEqual(1);
    expect(visao.zoom).toBeGreaterThanOrEqual(ZOOM_LEGIVEL);
    const centro = limites.x + limites.width / 2;
    expect(centro * visao.zoom + visao.x).toBeCloseTo(TELA.width / 2);
  });

  it("nunca passa de 100% ao encaixar poucos passos", () => {
    const { visao } = encaixar(caixa(0, 0), TELA);
    expect(visao.zoom).toBe(1);
  });

  it("não encolhe abaixo do mínimo legível quando o fluxo é grande demais", () => {
    const limites = limitesDosPassos([caixa(0, 0), caixa(5000, 2000)])!;
    const { visao, cabe } = encaixar(limites, TELA);
    expect(cabe).toBe(false);
    expect(visao.zoom).toBe(ZOOM_LEGIVEL);
    // o canto de cima à esquerda do fluxo fica à vista
    expect(visao.x).toBeGreaterThan(0);
    expect(visao.y).toBeGreaterThan(0);
  });

  it("abre o Flow Cobrança (organizado) legível, com o gatilho à vista", () => {
    const graph = organizarAutomaticamente(GRAFO_COBRANCA);
    const rects = retangulosDe(graph);
    const gatilho = rects.find((r) => graph.nodes.find((n) => n.id === r.id)?.type === "gatilho")!;
    const visao = visaoInicial(rects, gatilho, TELA);
    expect(visao.zoom).toBeGreaterThanOrEqual(ZOOM_LEGIVEL);
    const area = areaVisivel(visao, TELA);
    expect(gatilho.x).toBeGreaterThanOrEqual(area.x);
    expect(gatilho.y).toBeGreaterThanOrEqual(area.y);
    expect(gatilho.x + gatilho.width).toBeLessThanOrEqual(area.x + area.width);
    expect(gatilho.y + gatilho.height).toBeLessThanOrEqual(area.y + area.height);
  });

  it("mesmo sem organizar, o Flow de venda não abre menor que o mínimo legível", () => {
    const rects = retangulosDe(GRAFO_VENDA);
    const visao = visaoInicial(rects, rects[0], { width: 700, height: 560 });
    expect(visao.zoom).toBeGreaterThanOrEqual(ZOOM_LEGIVEL);
  });

  it("sem passos devolve uma visão padrão", () => {
    expect(visaoInicial([], undefined, TELA).zoom).toBe(1);
  });

  it("focar no passo centraliza e sobe para a escala legível", () => {
    const passo = caixa(1000, 500);
    const visao = focarNoPasso(passo, TELA, 0.3);
    expect(visao.zoom).toBe(ZOOM_LEGIVEL);
    expect((passo.x + passo.width / 2) * visao.zoom + visao.x).toBeCloseTo(TELA.width / 2);
    expect((passo.y + passo.height / 2) * visao.zoom + visao.y).toBeCloseTo(TELA.height / 2);
    expect(focarNoPasso(passo, TELA, 1.4).zoom).toBe(1.4);
  });

  it("centralizarEm e areaVisivel são inversos", () => {
    const visao = centralizarEm({ x: 400, y: 300 }, TELA, 0.8);
    const area = areaVisivel(visao, TELA);
    expect(area.x + area.width / 2).toBeCloseTo(400);
    expect(area.y + area.height / 2).toBeCloseTo(300);
  });
});

describe("mini-mapa e altura", () => {
  it("diz se o fluxo cabe na tela (mini-mapa some)", () => {
    const limites = limitesDosPassos([caixa(0, 0), caixa(300, 0)])!;
    const { visao } = encaixar(limites, TELA);
    expect(cabeNaTela(limites, visao, TELA)).toBe(true);
    expect(cabeNaTela(limites, { x: -2000, y: 0, zoom: 1 }, TELA)).toBe(false);
    expect(cabeNaTela(null, { x: 0, y: 0, zoom: 1 }, TELA)).toBe(true);
  });

  it("a altura do canvas acompanha o conteúdo, dentro dos limites", () => {
    const pouco = limitesDosPassos([caixa(0, 0), caixa(300, 0)]);
    const muito = limitesDosPassos([caixa(0, 0), caixa(0, 3000)]);
    expect(alturaIdeal(pouco, { minima: 520, maxima: 700 })).toBe(520);
    expect(alturaIdeal(muito, { minima: 520, maxima: 700 })).toBe(700);
    expect(alturaIdeal(null, { minima: 520, maxima: 700 })).toBe(520);
    const medio = limitesDosPassos([caixa(0, 0), caixa(0, 400)]);
    expect(alturaIdeal(medio, { minima: 300, maxima: 900 })).toBe(400 + CAIXA_ALTURA + 96);
  });
});

describe("navegação por setas", () => {
  const passos = [
    { id: "a", ...caixa(0, 0) },
    { id: "b", ...caixa(300, 0) },
    { id: "c", ...caixa(300, 200) },
    { id: "d", ...caixa(600, 0) },
  ];
  it("vai para o vizinho mais alinhado na direção", () => {
    expect(vizinhoNaDirecao(passos, "a", "direita")).toBe("b");
    expect(vizinhoNaDirecao(passos, "b", "direita")).toBe("d");
    expect(vizinhoNaDirecao(passos, "b", "baixo")).toBe("c");
    expect(vizinhoNaDirecao(passos, "c", "cima")).toBe("b");
    expect(vizinhoNaDirecao(passos, "d", "esquerda")).toBe("b");
  });
  it("devolve null quando não há ninguém naquela direção", () => {
    expect(vizinhoNaDirecao(passos, "a", "esquerda")).toBeNull();
    expect(vizinhoNaDirecao(passos, "a", "cima")).toBeNull();
    expect(vizinhoNaDirecao(passos, "inexistente", "direita")).toBeNull();
  });
});

describe("organizar em linhas", () => {
  const largura = (g: FluxoGraph) =>
    Math.max(...g.nodes.map((n) => n.position.x)) - Math.min(...g.nodes.map((n) => n.position.x));
  const altura = (g: FluxoGraph) =>
    Math.max(...g.nodes.map((n) => n.position.y)) - Math.min(...g.nodes.map((n) => n.position.y));

  it("quebra um fluxo longo em linhas em vez de uma tira horizontal", () => {
    const organizado = organizarAutomaticamente(GRAFO_COBRANCA);
    const colunas = new Set(organizado.nodes.map((n) => n.position.x)).size;
    expect(colunas).toBeLessThanOrEqual(COLUNAS_POR_LINHA);
    expect(largura(organizado)).toBeLessThanOrEqual((COLUNAS_POR_LINHA - 1) * 300);
    expect(altura(organizado)).toBeGreaterThan(300);
    // nenhum passo em cima de outro
    const posicoes = organizado.nodes.map((n) => `${n.position.x},${n.position.y}`);
    expect(new Set(posicoes).size).toBe(organizado.nodes.length);
    expect(organizado.edges).toEqual(GRAFO_COBRANCA.edges);
    expect(organizado.nodes.length).toBe(GRAFO_COBRANCA.nodes.length);
  });

  it("mantém a tira única quando o fluxo é curto", () => {
    const nos = GRAFO_COBRANCA.nodes.slice(0, 3);
    const curto: FluxoGraph = {
      nodes: nos,
      edges: GRAFO_COBRANCA.edges.filter(
        (e) => nos.some((n) => n.id === e.source) && nos.some((n) => n.id === e.target),
      ),
    };
    const organizado = organizarAutomaticamente(curto);
    expect(new Set(organizado.nodes.map((n) => n.position.y)).size).toBeLessThanOrEqual(2);
  });

  it("respeita o número de colunas por linha pedido", () => {
    const organizado = organizarAutomaticamente(GRAFO_COBRANCA, 2);
    expect(new Set(organizado.nodes.map((n) => n.position.x)).size).toBeLessThanOrEqual(2);
  });

  it("o fluxo organizado abre legível numa tela comum", () => {
    const organizado = organizarAutomaticamente(GRAFO_COBRANCA);
    const limites = limitesDosPassos(retangulosDe(organizado))!;
    const { cabe } = encaixar(limites, { width: 1000, height: 700 });
    expect(cabe).toBe(true);
  });
});
