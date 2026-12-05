// Gera os gráficos SVG do relatório de capacidade a partir dos números medidos.
//   node tests/load/mobimedical/graficos.mjs
// Lê docs/licitacao/mobimedical/resultados.json e grava os .svg ao lado.
// Sem dependências. Cores: paleta de referência (azul = depois, laranja = antes),
// com tema escuro próprio via prefers-color-scheme.

import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const raiz = join(dirname(fileURLToPath(import.meta.url)), "../../..");
const pasta = join(raiz, "docs/licitacao/mobimedical");
const dados = JSON.parse(readFileSync(join(pasta, "resultados.json"), "utf8"));

const estilo = `<style>
  svg { --bg:#fcfcfb; --t1:#0b0b0b; --t2:#52514e; --grid:#e4e3df; --s1:#2a78d6; --s2:#eb6834; --s3:#1baf7a; --lim:#8a8984; }
  @media (prefers-color-scheme: dark) {
    svg { --bg:#1a1a19; --t1:#f0efec; --t2:#c3c2b7; --grid:#3a3936; --s1:#3987e5; --s2:#d95926; --s3:#199e70; --lim:#9b9a94; }
  }
  .bg { fill: var(--bg); } .t1 { fill: var(--t1); } .t2 { fill: var(--t2); }
  .grid { stroke: var(--grid); stroke-width: 1; } .s1 { fill: var(--s1); } .s2 { fill: var(--s2); } .s3 { fill: var(--s3); }
  .l1 { stroke: var(--s1); } .l2 { stroke: var(--s2); } .l3 { stroke: var(--s3); } .lim { stroke: var(--lim); stroke-dasharray: 4 4; }
  text { font-family: system-ui, -apple-system, "Segoe UI", sans-serif; }
</style>`;

const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;");
const fmt = (n) =>
  n >= 100
    ? Math.round(n).toLocaleString("pt-BR")
    : n.toLocaleString("pt-BR", { maximumFractionDigits: 1 });

// Barras horizontais agrupadas (antes x depois), escala linear do zero.
function barrasAntesDepois({
  titulo,
  subtitulo,
  itens,
  unidade,
  arquivo,
  legenda = ["Antes", "Depois da correção"],
}) {
  const L = 760,
    esq = 230,
    dir = 70,
    topo = 78,
    linha = 46;
  const A = topo + itens.length * linha + 40;
  const max = Math.max(...itens.flatMap((i) => [i.antes, i.depois]));
  const x = (v) => esq + (v / max) * (L - esq - dir);
  const passos = 4;
  let g = "";
  for (let k = 0; k <= passos; k++) {
    const v = (max / passos) * k;
    g += `<line class="grid" x1="${x(v)}" x2="${x(v)}" y1="${topo - 6}" y2="${A - 34}"/>`;
    g += `<text class="t2" x="${x(v)}" y="${A - 18}" font-size="11" text-anchor="middle">${fmt(v)} ${unidade}</text>`;
  }
  itens.forEach((it, i) => {
    const y = topo + i * linha;
    g += `<text class="t1" x="${esq - 10}" y="${y + 18}" font-size="12" text-anchor="end">${esc(it.nome)}</text>`;
    g += `<rect class="s2" x="${esq}" y="${y + 2}" width="${Math.max(2, x(it.antes) - esq)}" height="14" rx="4"><title>${esc(it.nome)} antes: ${fmt(it.antes)} ${unidade}</title></rect>`;
    g += `<text class="t2" x="${x(it.antes) + 6}" y="${y + 13}" font-size="11">${fmt(it.antes)}</text>`;
    g += `<rect class="s1" x="${esq}" y="${y + 18}" width="${Math.max(2, x(it.depois) - esq)}" height="14" rx="4"><title>${esc(it.nome)} depois: ${fmt(it.depois)} ${unidade}</title></rect>`;
    g += `<text class="t2" x="${x(it.depois) + 6}" y="${y + 29}" font-size="11">${fmt(it.depois)}</text>`;
  });
  const leg = `<rect class="s2" x="${esq}" y="52" width="12" height="12" rx="3"/><text class="t2" x="${esq + 18}" y="62" font-size="12">${esc(legenda[0])}</text>
  <rect class="s1" x="${esq + 250}" y="52" width="12" height="12" rx="3"/><text class="t2" x="${esq + 268}" y="62" font-size="12">${esc(legenda[1])}</text>`;
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${L} ${A}" width="${L}" height="${A}" role="img" aria-label="${esc(titulo)}">${estilo}
<rect class="bg" width="${L}" height="${A}" rx="8"/>
<text class="t1" x="20" y="28" font-size="16" font-weight="600">${esc(titulo)}</text>
<text class="t2" x="20" y="46" font-size="12">${esc(subtitulo)}</text>${leg}${g}</svg>`;
  writeFileSync(join(pasta, arquivo), svg + "\n");
}

// Linhas: demanda de CPU do banco x multiplicador, com faixas de capacidade.
function linhasDemanda({ titulo, subtitulo, series, limites, arquivo, eixoX, maxY: topoY }) {
  const L = 800,
    A = 400,
    esq = 60,
    dir = 210,
    topo = 70,
    base = A - 50;
  const xs = eixoX;
  const maxY = topoY;
  const x = (v) => esq + ((v - xs[0]) / (xs[xs.length - 1] - xs[0])) * (L - esq - dir);
  const y = (v) => base - (v / maxY) * (base - topo);
  let g = "";
  for (let k = 0; k <= 4; k++) {
    const v = (maxY / 4) * k;
    g += `<line class="grid" x1="${esq}" x2="${L - dir}" y1="${y(v)}" y2="${y(v)}"/><text class="t2" x="${esq - 8}" y="${y(v) + 4}" font-size="11" text-anchor="end">${fmt(v)}</text>`;
  }
  for (const v of xs)
    g += `<text class="t2" x="${x(v)}" y="${base + 18}" font-size="11" text-anchor="middle">${v}x</text>`;
  for (const l of limites) {
    g += `<line class="lim" x1="${esq}" x2="${L - dir}" y1="${y(l.valor)}" y2="${y(l.valor)}" stroke-width="1.5"/>`;
    g += `<text class="t2" x="${L - dir + 6}" y="${y(l.valor) + 4}" font-size="11">${esc(l.nome)}</text>`;
  }
  series.forEach((s, i) => {
    const cls = ["l2", "l1", "l3"][i];
    const fill = ["s2", "s1", "s3"][i];
    const d = s.pontos
      .map((p, k) => `${k ? "L" : "M"}${x(p[0]).toFixed(1)},${y(p[1]).toFixed(1)}`)
      .join(" ");
    g += `<path class="${cls}" d="${d}" fill="none" stroke-width="2"/>`;
    for (const p of s.pontos)
      g += `<circle class="${fill}" cx="${x(p[0])}" cy="${y(p[1])}" r="4"><title>${esc(s.nome)} ${p[0]}x: ${fmt(p[1])} vCPU</title></circle>`;
    const ult = s.pontos[s.pontos.length - 1];
    g += `<text class="t1" x="${x(ult[0]) + (s.rotuloDireita ? 8 : -6)}" y="${y(ult[1]) - 9}" font-size="12" text-anchor="${s.rotuloDireita ? "start" : "end"}">${esc(s.rotulo ?? `${s.nome} (${fmt(ult[1])})`)}</text>`;
  });
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ${L} ${A}" width="${L}" height="${A}" role="img" aria-label="${esc(titulo)}">${estilo}
<rect class="bg" width="${L}" height="${A}" rx="8"/>
<text class="t1" x="20" y="28" font-size="16" font-weight="600">${esc(titulo)}</text>
<text class="t2" x="20" y="46" font-size="12">${esc(subtitulo)}</text>
<text class="t2" x="${esq}" y="${topo - 10}" font-size="11">vCPU de banco ocupadas no pico</text>
${g}</svg>`;
  writeFileSync(join(pasta, arquivo), svg + "\n");
}

barrasAntesDepois({ ...dados.graficos.rpc, arquivo: "grafico-rpc-antes-depois.svg" });
barrasAntesDepois({ ...dados.graficos.bff, arquivo: "grafico-bff-latencia.svg" });
linhasDemanda({ ...dados.graficos.demanda, arquivo: "grafico-demanda-banco.svg" });
console.log("ok");
