import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";
import { beforeAll, describe, expect, it } from "vitest";

type Scan = (
  file: string,
  source: string,
) => { any: number; corSolta: number; textoIngles: number; textoProibido: number };

const ROOT = path.resolve(__dirname, "../..");
let scanTypeScript: Scan;

beforeAll(() => {
  // O Node carrega o script direto (o mesmo código do `bun run padrao`), sem passar pelo transformador do Vite.
  const carregar = createRequire(path.join(ROOT, "package.json"));
  scanTypeScript = (carregar("./scripts/padrao-eva-check.mjs") as { scanTypeScript: Scan })
    .scanTypeScript;
});

/** Arquivos do modo vendedor: tudo que o Trem V1 cria nas três áreas. */
function arquivosDoModoVendedor(): string[] {
  const achados: string[] = [];
  const andar = (dir: string) => {
    if (!fs.existsSync(dir)) return;
    for (const entrada of fs.readdirSync(dir, { withFileTypes: true })) {
      const caminho = path.join(dir, entrada.name);
      if (entrada.isDirectory()) andar(caminho);
      else if (/\.tsx?$/.test(entrada.name)) achados.push(caminho);
    }
  };
  andar(path.join(ROOT, "src/components/eva/vender"));
  andar(path.join(ROOT, "src/lib/eva/vender"));
  const paginas = path.join(ROOT, "src/pages/v11");
  for (const nome of fs.readdirSync(paginas))
    if (/^Vender.*\.tsx?$/.test(nome)) achados.push(path.join(paginas, nome));
  return achados;
}

const rel = (arquivo: string) => path.relative(ROOT, arquivo).replaceAll("\\", "/");

describe("padrão da Eva nos arquivos do modo vendedor", () => {
  const arquivos = arquivosDoModoVendedor();

  it("encontra os arquivos do modo vendedor", () => {
    expect(arquivos.length).toBeGreaterThan(0);
    expect(arquivos.some((f) => f.endsWith("contract.ts"))).toBe(true);
  });

  it("nenhum usa any, cor solta, texto proibido ou palavra em inglês na tela", () => {
    const problemas: string[] = [];
    for (const arquivo of arquivos) {
      const r = scanTypeScript(arquivo, fs.readFileSync(arquivo, "utf8"));
      if (r.any > 0) problemas.push(`${rel(arquivo)}: ${r.any} uso(s) de any`);
      if (r.corSolta > 0) problemas.push(`${rel(arquivo)}: ${r.corSolta} cor(es) solta(s)`);
      if (r.textoIngles > 0) problemas.push(`${rel(arquivo)}: ${r.textoIngles} texto(s) em inglês`);
      if (r.textoProibido > 0)
        problemas.push(`${rel(arquivo)}: ${r.textoProibido} texto(s) proibido(s)`);
    }
    expect(problemas).toEqual([]);
  });

  it("nenhum tem #hex, rgb( ou classe de paleta crua (varredura por texto)", () => {
    const paleta =
      "slate|gray|zinc|neutral|stone|red|orange|amber|yellow|lime|green|emerald|teal|cyan|sky|blue|indigo|violet|purple|fuchsia|pink|rose";
    const padroes = [
      /(?<![\w&])#(?:[0-9a-fA-F]{8}|[0-9a-fA-F]{6}|(?=[0-9a-fA-F]{0,3}[a-fA-F])[0-9a-fA-F]{3,4})(?![\w-])/,
      /\b(?:rgba?|hsla?|oklch)\(\s*(?!var\()/,
      new RegExp(
        `(?<![\\w-])(?:bg|text|border|ring|fill|stroke|from|via|to)-(?:(?:${paleta})-\\d{2,3}|white|black)(?![\\w-])`,
      ),
    ];
    const problemas: string[] = [];
    for (const arquivo of arquivos) {
      fs.readFileSync(arquivo, "utf8")
        .split("\n")
        .forEach((linha, i) => {
          if (padroes.some((p) => p.test(linha))) problemas.push(`${rel(arquivo)}:${i + 1}`);
        });
    }
    expect(problemas).toEqual([]);
  });

  it("nenhum tem any explícito (varredura por texto)", () => {
    const problemas: string[] = [];
    for (const arquivo of arquivos) {
      fs.readFileSync(arquivo, "utf8")
        .split("\n")
        .forEach((linha, i) => {
          const semComentario = linha.replace(/\/\/.*$/, "").replace(/\/\*.*?\*\//g, "");
          if (/(:\s*any\b|<any>|\bas any\b|\bany\[\]|Array<any>)/.test(semComentario))
            problemas.push(`${rel(arquivo)}:${i + 1}`);
        });
    }
    expect(problemas).toEqual([]);
  });
});
