/**
 * Cálculos puros de zoom, encaixe e navegação do canvas do Flow. Sem React e sem React Flow:
 * a tela só aplica o resultado. Coordenadas do "mundo" são as posições dos passos; a tela usa
 * { x, y, zoom } como o React Flow (ponto do mundo -> pixel = ponto * zoom + x/y).
 */

export type Retangulo = { x: number; y: number; width: number; height: number };
export type Tamanho = { width: number; height: number };
export type Visao = { x: number; y: number; zoom: number };
export type Direcao = "esquerda" | "direita" | "cima" | "baixo";

/** Menor escala em que o texto da caixa ainda se lê. Nunca abrimos abaixo disso. */
export const ZOOM_LEGIVEL = 0.6;
/** Limites do zoom manual (roda, pinça e botões). */
export const ZOOM_MIN = 0.25;
export const ZOOM_MAX = 2;
/** Tamanho padrão de uma caixa enquanto o React Flow ainda não mediu. */
export const CAIXA_LARGURA = 240;
export const CAIXA_ALTURA = 130;
const MARGEM = 48;

const entre = (valor: number, min: number, max: number) => Math.min(max, Math.max(min, valor));

export function limitarZoom(zoom: number): number {
  return entre(Number.isFinite(zoom) ? zoom : 1, ZOOM_MIN, ZOOM_MAX);
}

/** Retângulo que envolve todos os passos, ou null quando não há nenhum. */
export function limitesDosPassos(retangulos: readonly Retangulo[]): Retangulo | null {
  if (!retangulos.length) return null;
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (const r of retangulos) {
    minX = Math.min(minX, r.x);
    minY = Math.min(minY, r.y);
    maxX = Math.max(maxX, r.x + r.width);
    maxY = Math.max(maxY, r.y + r.height);
  }
  return { x: minX, y: minY, width: maxX - minX, height: maxY - minY };
}

/** Escala em que o retângulo cabe inteiro na tela (pode ser menor que a legível). */
export function zoomParaEncaixar(limites: Retangulo, tela: Tamanho, margem = MARGEM): number {
  const livreL = Math.max(1, tela.width - margem * 2);
  const livreA = Math.max(1, tela.height - margem * 2);
  return Math.min(livreL / Math.max(1, limites.width), livreA / Math.max(1, limites.height));
}

/** Visão que põe o ponto do mundo no centro da tela. */
export function centralizarEm(ponto: { x: number; y: number }, tela: Tamanho, zoom: number): Visao {
  return { zoom, x: tela.width / 2 - ponto.x * zoom, y: tela.height / 2 - ponto.y * zoom };
}

/**
 * "Ajustar à tela": encaixa tudo, mas nunca abaixo da escala mínima legível. Se não couber
 * (`cabe` falso), fica na escala mínima com o canto de cima à esquerda do fluxo à vista; o resto
 * se alcança arrastando ou rolando.
 */
export function encaixar(
  limites: Retangulo,
  tela: Tamanho,
  opcoes: { margem?: number; minimo?: number; maximo?: number } = {},
): { visao: Visao; cabe: boolean } {
  const margem = opcoes.margem ?? MARGEM;
  const minimo = opcoes.minimo ?? ZOOM_LEGIVEL;
  const maximo = Math.max(minimo, opcoes.maximo ?? 1);
  const ideal = zoomParaEncaixar(limites, tela, margem);
  const cabe = ideal >= minimo;
  const zoom = entre(ideal, minimo, maximo);
  if (cabe) {
    return {
      cabe,
      visao: centralizarEm(
        { x: limites.x + limites.width / 2, y: limites.y + limites.height / 2 },
        tela,
        zoom,
      ),
    };
  }
  return { cabe, visao: { zoom, x: margem - limites.x * zoom, y: margem - limites.y * zoom } };
}

/**
 * Visão ao abrir um Flow: se tudo cabe numa escala legível, encaixa tudo; senão abre na escala
 * mínima legível com o gatilho (ou o primeiro passo) à vista, no canto esquerdo e centralizado na
 * altura.
 */
export function visaoInicial(
  retangulos: readonly Retangulo[],
  primeiro: Retangulo | undefined,
  tela: Tamanho,
): Visao {
  const limites = limitesDosPassos(retangulos);
  if (!limites) return { x: MARGEM, y: MARGEM, zoom: 1 };
  const { visao, cabe } = encaixar(limites, tela);
  if (cabe || !primeiro) return visao;
  return {
    zoom: visao.zoom,
    x: MARGEM - primeiro.x * visao.zoom,
    y: tela.height / 2 - (primeiro.y + primeiro.height / 2) * visao.zoom,
  };
}

/** "Focar no passo": centraliza o passo e sobe para a escala legível se estiver menor. */
export function focarNoPasso(passo: Retangulo, tela: Tamanho, zoomAtual: number): Visao {
  const zoom = entre(Math.max(zoomAtual, ZOOM_LEGIVEL), ZOOM_MIN, ZOOM_MAX);
  return centralizarEm({ x: passo.x + passo.width / 2, y: passo.y + passo.height / 2 }, tela, zoom);
}

/** Pedaço do mundo que a tela mostra agora. */
export function areaVisivel(visao: Visao, tela: Tamanho): Retangulo {
  return {
    x: -visao.x / visao.zoom,
    y: -visao.y / visao.zoom,
    width: tela.width / visao.zoom,
    height: tela.height / visao.zoom,
  };
}

/** O fluxo inteiro cabe na tela com essa escala? (mini-mapa some quando sim) */
export function cabeNaTela(limites: Retangulo | null, visao: Visao, tela: Tamanho): boolean {
  if (!limites) return true;
  const a = areaVisivel(visao, tela);
  return (
    limites.x >= a.x - 1 &&
    limites.y >= a.y - 1 &&
    limites.x + limites.width <= a.x + a.width + 1 &&
    limites.y + limites.height <= a.y + a.height + 1
  );
}

/** Altura do canvas que acompanha o conteúdo: sem faixa vazia enorme, sem passar do máximo. */
export function alturaIdeal(
  limites: Retangulo | null,
  opcoes: { minima?: number; maxima: number; zoom?: number },
): number {
  const minima = opcoes.minima ?? 420;
  const maxima = Math.max(minima, opcoes.maxima);
  if (!limites) return minima;
  const zoom = opcoes.zoom ?? 1;
  return Math.round(entre(limites.height * zoom + MARGEM * 2, minima, maxima));
}

/** Passo mais próximo na direção da seta (para navegar pelo teclado). */
export function vizinhoNaDirecao(
  passos: readonly (Retangulo & { id: string })[],
  atualId: string,
  direcao: Direcao,
): string | null {
  const atual = passos.find((p) => p.id === atualId);
  if (!atual) return null;
  const cx = atual.x + atual.width / 2;
  const cy = atual.y + atual.height / 2;
  let melhor: { id: string; custo: number } | null = null;
  for (const p of passos) {
    if (p.id === atualId) continue;
    const dx = p.x + p.width / 2 - cx;
    const dy = p.y + p.height / 2 - cy;
    const [principal, lateral] =
      direcao === "direita"
        ? [dx, dy]
        : direcao === "esquerda"
          ? [-dx, dy]
          : direcao === "baixo"
            ? [dy, dx]
            : [-dy, dx];
    if (principal <= 1) continue;
    // O desvio lateral pesa mais, para a seta seguir a linha/coluna em que o passo está.
    const custo = principal + Math.abs(lateral) * 2.5;
    if (!melhor || custo < melhor.custo) melhor = { id: p.id, custo };
  }
  return melhor?.id ?? null;
}

/** Zoom pelos botões: multiplica a escala mantendo o centro da tela no mesmo ponto do mundo. */
export function zoomEmTorno(visao: Visao, tela: Tamanho, fator: number): Visao {
  const zoom = limitarZoom(visao.zoom * fator);
  const mundoX = (tela.width / 2 - visao.x) / visao.zoom;
  const mundoY = (tela.height / 2 - visao.y) / visao.zoom;
  return { zoom, x: tela.width / 2 - mundoX * zoom, y: tela.height / 2 - mundoY * zoom };
}
