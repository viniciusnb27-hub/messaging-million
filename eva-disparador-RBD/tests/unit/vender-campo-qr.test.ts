import { describe, expect, it } from "vitest";
import {
  qrCodewords,
  qrDataCodewords,
  qrFormatBits,
  qrFunctionMap,
  qrMatrix,
  qrSvg,
  QrTooLongError,
  rsRemainder,
} from "@/components/eva/vender/campo/qr";
import { fieldWhatsappHref } from "@/lib/eva/vender/contract";

/** Leitor mínimo, só para provar que posição, máscara e intercalação batem com o gerador. */
function decodeText(matrix: boolean[][]): string {
  const size = matrix.length;
  const version = (size - 17) / 4;
  // Formato (cópia 1): bits 0..7 na linha 8 e bits 8..14 na coluna 8, como no gerador.
  const read = (x: number, y: number) => (matrix[y][x] ? 1 : 0);
  let fmt = 0;
  for (let i = 0; i <= 5; i++) fmt |= read(8, i) << i;
  fmt |= read(8, 7) << 6;
  fmt |= read(8, 8) << 7;
  fmt |= read(7, 8) << 8;
  for (let i = 9; i < 15; i++) fmt |= read(14 - i, 8) << i;
  let mask = -1;
  for (let m = 0; m < 8; m++) if (qrFormatBits(m) === fmt) mask = m;
  expect(mask).toBeGreaterThanOrEqual(0);

  const cond = [
    (x: number, y: number) => (x + y) % 2 === 0,
    (_x: number, y: number) => y % 2 === 0,
    (x: number) => x % 3 === 0,
    (x: number, y: number) => (x + y) % 3 === 0,
    (x: number, y: number) => (Math.floor(x / 3) + Math.floor(y / 2)) % 2 === 0,
    (x: number, y: number) => ((x * y) % 2) + ((x * y) % 3) === 0,
    (x: number, y: number) => (((x * y) % 2) + ((x * y) % 3)) % 2 === 0,
    (x: number, y: number) => (((x + y) % 2) + ((x * y) % 3)) % 2 === 0,
  ][mask];

  // Mapa de módulos de função reconstruído a partir de um QR vazio da mesma versão.
  const fn = qrFunctionMap(version);
  const bits: number[] = [];
  for (let right = size - 1; right >= 1; right -= 2) {
    if (right === 6) right = 5;
    for (let vert = 0; vert < size; vert++) {
      for (let j = 0; j < 2; j++) {
        const x = right - j;
        const y = ((right + 1) & 2) === 0 ? size - 1 - vert : vert;
        if (!fn[y][x]) bits.push(read(x, y) ^ (cond(x, y) ? 1 : 0));
      }
    }
  }
  const codewords: number[] = [];
  for (let i = 0; i + 8 <= bits.length; i += 8) {
    codewords.push(bits.slice(i, i + 8).reduce((a, b) => (a << 1) | b, 0));
  }
  // Desintercala (correção M).
  const blocksTable = [1, 1, 1, 2, 2, 4, 4, 4, 5, 5];
  const eccTable = [10, 16, 26, 18, 24, 16, 18, 22, 22, 26];
  const nb = blocksTable[version - 1];
  const ecc = eccTable[version - 1];
  const total = codewords.length;
  const numShort = nb - (total % nb);
  const shortLen = Math.floor(total / nb);
  const blocks: number[][] = Array.from({ length: nb }, () => []);
  let k = 0;
  for (let i = 0; i <= shortLen; i++) {
    for (let j = 0; j < nb; j++) {
      if (i === shortLen - ecc && j < numShort) blocks[j].push(-1);
      else blocks[j].push(codewords[k++]);
    }
  }
  const data: number[] = [];
  blocks.forEach((block) => {
    const clean = block.filter((v) => v !== -1);
    const dat = clean.slice(0, clean.length - ecc);
    expect(rsRemainder(dat, ecc)).toEqual(clean.slice(clean.length - ecc));
    data.push(...dat);
  });
  // Modo byte.
  const stream = data.flatMap((b) => Array.from({ length: 8 }, (_, i) => (b >> (7 - i)) & 1));
  const num = (from: number, n: number) =>
    stream.slice(from, from + n).reduce((a, b) => (a << 1) | b, 0);
  expect(num(0, 4)).toBe(0b0100);
  const countBits = version <= 9 ? 8 : 16;
  const len = num(4, countBits);
  const out: number[] = [];
  for (let i = 0; i < len; i++) out.push(num(4 + countBits + i * 8, 8));
  return new TextDecoder().decode(new Uint8Array(out));
}

describe("Reed-Solomon", () => {
  it("bate com o exemplo clássico HELLO WORLD (1-M)", () => {
    const data = [32, 91, 11, 120, 209, 114, 220, 77, 67, 64, 236, 17, 236, 17, 236, 17];
    expect(rsRemainder(data, 10)).toEqual([196, 35, 39, 119, 235, 215, 231, 226, 93, 23]);
  });
});

describe("capacidade (correção M, modo byte)", () => {
  it("segue a tabela da norma", () => {
    expect([1, 2, 3, 4, 5, 6, 7, 8, 9, 10].map(qrDataCodewords)).toEqual([
      16, 28, 44, 64, 86, 108, 124, 154, 182, 216,
    ]);
  });

  it("recusa texto grande demais", () => {
    expect(() => qrMatrix("x".repeat(300))).toThrow(QrTooLongError);
  });
});

describe("matriz", () => {
  it("tem finders, temporização e módulo escuro fixos", () => {
    const m = qrMatrix("https://wa.me/5541997264473");
    const size = m.length;
    expect((size - 17) % 4).toBe(0);
    for (const [cx, cy] of [
      [3, 3],
      [size - 4, 3],
      [3, size - 4],
    ]) {
      expect(m[cy][cx]).toBe(true);
      expect(m[cy - 1][cx - 1]).toBe(true);
      expect(m[cy - 2][cx - 2]).toBe(false);
      expect(m[cy - 3][cx - 3]).toBe(true);
    }
    for (let i = 8; i < size - 8; i++) expect(m[6][i]).toBe(i % 2 === 0);
    expect(m[size - 8][8]).toBe(true);
  });

  it("é determinística", () => {
    expect(qrMatrix("abc")).toEqual(qrMatrix("abc"));
  });

  it("volta ao texto original (sem acento, com acento e link de campo)", () => {
    const url = fieldWhatsappHref("5541997264473", "MobiMedical", "ABC123");
    for (const text of [
      "A",
      "Olá, Eva! Quantos produtos?",
      url,
      "x".repeat(150),
      "y".repeat(210),
    ]) {
      expect(decodeText(qrMatrix(text))).toBe(text);
    }
  });

  it("o link de campo cabe em uma versão pequena (leitura fácil na tela)", () => {
    const url = fieldWhatsappHref("5541997264473", "MobiPedidos", "ABC123");
    expect(qrCodewords(url).version).toBeLessThanOrEqual(7);
  });
});

describe("qrSvg", () => {
  it("devolve lado com zona de silêncio e caminho", () => {
    const { side, path } = qrSvg("abc");
    expect(side).toBe(21 + 8);
    expect(path.startsWith("M")).toBe(true);
  });
});
