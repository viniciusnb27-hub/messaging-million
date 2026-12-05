import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  avaliarDisco,
  classificarArquivo,
  discoSuficienteParaArquivo,
  listarZips,
  mesValido,
  prefixosLote,
  selecionarArquivos,
  ultimoMes,
  validarContagens,
} from "../../deploy/infrastructure/llm-node/lead-data-api/receita-atualizar-lib.mjs";

const dir = "deploy/infrastructure/llm-node/lead-data-api";
const GB = 1024 ** 3;

const xml = (itens: Array<[string, number | null]>) =>
  `<d:multistatus>${itens
    .map(
      ([h, b]) =>
        `<d:response><d:href>${h}</d:href>${b === null ? "" : `<d:getcontentlength>${b}</d:getcontentlength>`}</d:response>`,
    )
    .join("")}</d:multistatus>`;

describe("receita-atualizar-lib", () => {
  it("acha o mês mais recente", () => {
    const x = xml([
      ["/public.php/webdav/2026-09/", null],
      ["/public.php/webdav/2026-10/", null],
      ["/public.php/webdav/cnpj.tar.gz", 5],
    ]);
    expect(ultimoMes(x)).toBe("2026-10");
    expect(ultimoMes("<x/>")).toBeNull();
  });

  it("lista só ZIPs com nome seguro e seleciona as quatro tabelas em ordem", () => {
    const x = xml([
      ["/public.php/webdav/2026-10/", null],
      ["/public.php/webdav/2026-10/Estabelecimentos10.zip", 3],
      ["/public.php/webdav/2026-10/Estabelecimentos2.zip", 2],
      ["/public.php/webdav/2026-10/Socios0.zip", 9],
      ["/public.php/webdav/2026-10/Simples.zip", 4],
      ["/public.php/webdav/2026-10/Empresas0.zip", 1],
      ["/public.php/webdav/2026-10/Municipios.zip", 1],
      ["/public.php/webdav/2026-10/a;rm -rf.zip", 1],
    ]);
    const nomes = selecionarArquivos(listarZips(x)).map((z) => z.nome);
    expect(nomes).toEqual([
      "Municipios.zip",
      "Empresas0.zip",
      "Simples.zip",
      "Estabelecimentos2.zip",
      "Estabelecimentos10.zip",
    ]);
  });

  it("classifica arquivos", () => {
    expect(classificarArquivo("Socios1.zip")).toBeNull();
    expect(classificarArquivo("Cnaes.zip")).toBeNull();
    expect(classificarArquivo("Simples.zip")).toBe("simples");
  });

  it("aborta sem disco e passa com folga", () => {
    const base = { tabelasAtuaisBytes: 36 * GB, maiorZipBytes: 2.3 * GB };
    expect(avaliarDisco({ ...base, livreBytes: 75 * GB }).ok).toBe(true);
    const r = avaliarDisco({ ...base, livreBytes: 60 * GB });
    expect(r.ok).toBe(false);
    expect(r.motivo).toBe("disco_insuficiente");
    expect(discoSuficienteParaArquivo({ livreBytes: 35 * GB, zipBytes: 2.3 * GB })).toBe(true);
    expect(discoSuficienteParaArquivo({ livreBytes: 25 * GB, zipBytes: 2.3 * GB })).toBe(false);
  });

  it("valida contagem mínima", () => {
    const atual = {
      estabelecimentos: 72e6,
      empresas: 69e6,
      simples: 49e6,
      municipios: 5572,
      ativos: 28e6,
    };
    expect(validarContagens({ novo: { ...atual, estabelecimentos: 73e6 }, atual }).ok).toBe(true);
    const ruim = validarContagens({
      novo: { ...atual, estabelecimentos: 30e6, simples: 0, ativos: 10e6 },
      atual,
    });
    expect(ruim.ok).toBe(false);
    expect(ruim.falhas).toHaveLength(3);
  });

  it("gera 100 prefixos e valida mês", () => {
    const p = prefixosLote();
    expect(p).toHaveLength(100);
    expect(p[0]).toBe("00");
    expect(p[99]).toBe("99");
    expect(mesValido("2026-10")).toBe(true);
    expect(mesValido("2026-13")).toBe(false);
    expect(mesValido("../x")).toBe(false);
  });
});

describe("receita-atualizar SQL e job", () => {
  const sqlText = readFileSync(`${dir}/create-receita-atualizacao.sql`, "utf8");
  const job = readFileSync(`${dir}/receita-atualizar-job.mjs`, "utf8");

  it("não altera public.receita_* fora de trocar()", () => {
    const fora = sqlText.split("create or replace function receita_carga.trocar")[0];
    expect(fora).not.toMatch(/\b(alter|drop|truncate|delete|update)\b[^;]*public\.receita_/i);
    expect(sqlText).toMatch(/lock table public/);
  });

  it("job fica desligado por padrão, com baixa prioridade e sem crontab", () => {
    expect(job).toContain('RECEITA_ATUALIZAR_ENABLED !== "true"');
    expect(job).toContain('"nice", "-n", "19", "ionice", "-c3"');
    expect(job).toContain("disco insuficiente");
    expect(job).not.toMatch(/crontab\s+-/);
  });
});
