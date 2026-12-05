import { createHash } from "node:crypto";
import fs from "node:fs";
import os from "node:os";
import path from "node:path";
import { describe, expect, it } from "vitest";
// @ts-expect-error módulo .mjs sem tipos
import * as check from "../../scripts/padrao-eva-check.mjs";

const {
  scanTypeScript,
  checkMigrationSql,
  checkDollarQuoting,
  compareWithBaseline,
  checkMigrations,
  MIGRATION_VERSION_MAP,
} = check as {
  checkMigrations: (root: string, files: string[], baseFiles: string[]) => string[];
  MIGRATION_VERSION_MAP: string;
  scanTypeScript: (
    file: string,
    source: string,
  ) => { any: number; corSolta: number; textoProibido: number };
  checkMigrationSql: (file: string, sql: string) => string[];
  checkDollarQuoting: (file: string, sql: string) => string[];
  compareWithBaseline: (
    current: { telasLegado: string[]; contagens: Record<string, Record<string, number>> },
    baseline: { telasLegado: string[]; contagens: Record<string, Record<string, number>> },
  ) => string[];
};

describe("travas do padrão da Eva", () => {
  it("conta any explícito, cor solta e texto proibido, mas aceita tokens", () => {
    const ruim = scanTypeScript(
      "a.tsx",
      'const x: any = 1; export const A = () => <p className="bg-red-500 text-white">Painel C-Level</p>;',
    );
    expect(ruim).toEqual({
      any: 1,
      corSolta: 2,
      estiloInline: 0,
      textoProibido: 1,
      textoIngles: 0,
      logSemMensagem: 0,
    });
    const bom = scanTypeScript(
      "b.tsx",
      'export const B = () => <p className="bg-primary text-destructive" style={{ color: "hsl(var(--primary))" }}>Diretoria #12</p>;',
    );
    expect(bom).toEqual({
      any: 0,
      corSolta: 0,
      estiloInline: 0,
      textoProibido: 0,
      textoIngles: 0,
      logSemMensagem: 0,
    });
  });

  it("conta cor em style inline, mas aceita var(--token) e propriedades que não são cor", () => {
    const ruim = scanTypeScript(
      "e.tsx",
      'export const E = () => <div style={{ color: "red", background: cor, width: 10 }} />;',
    ) as { estiloInline: number };
    expect(ruim.estiloInline).toBe(2);
    const bom = scanTypeScript(
      "f.tsx",
      'export const F = () => <div style={{ background: `var(--${nome})`, color: "var(--primary)", height: 4 }} />;',
    ) as { estiloInline: number };
    expect(bom.estiloInline).toBe(0);
  });

  it("pega texto de tela em inglês, mas aceita português e termos de mercado", () => {
    const ingles = scanTypeScript(
      "c.tsx",
      'export const C = () => <button aria-label="Close dialog" onClick={() => toast.error("Failed to save")}>Save changes</button>;',
    );
    expect(ingles.textoIngles).toBe(3);
    const portugues = scanTypeScript(
      "d.tsx",
      'export const D = () => <button aria-label="Fechar janela">Salvar e pagar com PIX no WhatsApp</button>;',
    );
    expect(portugues.textoIngles).toBe(0);
  });

  it("exige revoke e justificativa em DEFINER, e RLS com policy em tabela nova", () => {
    const ruim = `
create table public.eva_x_itens (id uuid primary key);
create or replace function public.eva_x_listar() returns int language sql security definer as $$ select 1 $$;
grant execute on function public.eva_x_listar() to anon;
create or replace function public.listar() returns int language sql as $$ select 1 $$;
`;
    const problemas = checkMigrationSql("20261026300000_x.sql", ruim).join("\n");
    expect(problemas).toContain('sem "enable row level security"');
    expect(problemas).toContain("sem policy");
    expect(problemas).toContain('sem "revoke all on function');
    expect(problemas).toContain("GRANT para public/anon");
    expect(problemas).toContain("função public.listar fora do padrão de nome");

    const bom = `
-- SECURITY DEFINER (justificativa): authenticated não lê o schema private.
create or replace function public.eva_x_listar() returns int language sql security definer set search_path = '' as $$ select 1 $$;
revoke all on function public.eva_x_listar() from public, anon;
grant execute on function public.eva_x_listar() to authenticated;
create table public.eva_x_itens (id uuid primary key);
alter table public.eva_x_itens enable row level security;
create policy eva_x_itens_leitura on public.eva_x_itens for select to authenticated using (true);
`;
    expect(checkMigrationSql("20261026300000_x.sql", bom)).toEqual([]);
  });

  it("migration só aditiva: bloqueia drop table/schema/column, truncate e RLS desligada", () => {
    const ruim = `
drop table public.eva_x_itens;
drop schema eva_x cascade;
alter table public.eva_x_itens drop column valor;
truncate table public.eva_x_itens;
alter table public.eva_x_itens disable row level security;
`;
    const problemas = checkMigrationSql("20261031230000_d.sql", ruim);
    expect(problemas.filter((p) => p.includes("comando destrutivo"))).toHaveLength(4);
    expect(problemas.some((p) => p.includes("desliga RLS"))).toBe(true);

    const compensatoria = `
drop function if exists public.eva_x_velha();
drop policy if exists eva_x_leitura on public.eva_x_itens;
drop trigger if exists eva_x_trg on public.eva_x_itens;
drop view if exists public.eva_x_vw;
drop index if exists public.eva_x_idx;
alter table public.eva_x_itens drop constraint if exists eva_x_ck;
alter table public.eva_x_itens alter column valor drop not null;
create trigger eva_x_protege before truncate on public.eva_x_itens for each statement execute function public.eva_x_bloqueia();
revoke truncate on public.eva_x_itens from authenticated;
`;
    expect(
      checkMigrationSql("20261031230000_c.sql", compensatoria).filter((p) =>
        p.includes("destrutivo"),
      ),
    ).toEqual([]);

    const autorizada =
      "-- padrao-eva: destrutiva tabela criada hoje e nunca usada\ndrop table public.eva_x_itens;";
    expect(checkMigrationSql("20261031230000_a.sql", autorizada)).toEqual([]);
  });

  it("acusa delimitador de dólar quebrado ($$ que virou $)", () => {
    const quebrado = "create function f() returns int language sql as $\n select 1\n$$;\n";
    expect(checkDollarQuoting("m.sql", quebrado).length).toBeGreaterThan(0);
    const bom = "create function f() returns int language sql as $$\n select 1\n$$;\n";
    expect(checkDollarQuoting("m.sql", bom)).toEqual([]);
    const comTag = "do $tag$ begin perform 1; end $tag$; select '$1' as x, 'a$b';\n";
    expect(checkDollarQuoting("m.sql", comTag)).toEqual([]);
  });

  it("flag nova precisa de nome eva.<domínio>_<funcao> e dono", () => {
    const sql =
      "insert into private.eva_feature_flag_defaults(flag_key, enabled) values ('eva.Tela', false);";
    const problemas = checkMigrationSql("20261026300000_f.sql", sql).join("\n");
    expect(problemas).toContain("fora do padrão eva.<domínio>_<funcao>");
    expect(problemas).toContain("-- dono:");
  });

  it("baseline: legado fica, aumento e tela nova falham", () => {
    const baseline = { telasLegado: ["src/pages/A.tsx"], contagens: { any: { "src/a.ts": 2 } } };
    const igual = { telasLegado: ["src/pages/A.tsx"], contagens: { any: { "src/a.ts": 2 } } };
    expect(compareWithBaseline(igual, baseline)).toEqual([]);
    const pior = {
      telasLegado: ["src/pages/A.tsx", "src/pages/B.tsx"],
      contagens: { any: { "src/a.ts": 3, "src/novo.ts": 1 } },
    };
    expect(compareWithBaseline(pior, baseline)).toHaveLength(3);
  });
});

describe("trava de migration fora de ordem", () => {
  const dir = "supabase/migrations";
  const antigo = "20260101000000_mudanca.sql";
  const novo = "20260101000500_mudanca.sql";
  const base = [`${dir}/${antigo}`, `${dir}/20261107110000_ultima.sql`];

  function montar(par: Record<string, string>, conteudo = "select 1;\n") {
    const root = fs.mkdtempSync(path.join(os.tmpdir(), "padrao-eva-"));
    fs.mkdirSync(path.join(root, dir), { recursive: true });
    fs.mkdirSync(path.dirname(path.join(root, MIGRATION_VERSION_MAP)), { recursive: true });
    fs.writeFileSync(path.join(root, dir, novo), conteudo);
    fs.writeFileSync(
      path.join(root, MIGRATION_VERSION_MAP),
      JSON.stringify({
        pares: [
          {
            status: "renomeado",
            versaoProd: "20260101000500",
            arquivoAntes: antigo,
            arquivoDepois: novo,
            sha256Arquivo: createHash("sha256").update("select 1;\n").digest("hex"),
            ...par,
          },
        ],
      }),
    );
    return root;
  }

  function foraDeOrdem(root: string) {
    return checkMigrations(root, [`${dir}/${novo}`], base).filter((p) =>
      p.includes("fora de ordem"),
    );
  }

  it("aceita rename do mapa com o mesmo conteúdo", () => {
    expect(foraDeOrdem(montar({}))).toEqual([]);
  });

  it("recusa arquivo com conteúdo diferente do mapa", () => {
    expect(foraDeOrdem(montar({}, "select 2;\n"))).toHaveLength(1);
  });

  it("recusa par retido, versão diferente da de produção e nome antigo fora do main", () => {
    expect(foraDeOrdem(montar({ status: "retido_ordem_replay" }))).toHaveLength(1);
    expect(foraDeOrdem(montar({ versaoProd: "20260101000600" }))).toHaveLength(1);
    expect(foraDeOrdem(montar({ arquivoAntes: "20260101000100_outra.sql" }))).toHaveLength(1);
  });
});

describe("trava de log de falha em português", () => {
  it("conta logFailure/fail sem message e aceita com message", () => {
    const fonte = `
      import { failureLogger, logFailure } from "../_shared/failure-log.ts";
      const fail = failureLogger("x");
      fail("evento", "motivo");
      logFailure({ fn: "x", event: "e", reason: "r" });
      fail("evento", "motivo", { message: "Não consegui falar com a LSX." });
      logFailure({ fn: "x", event: "e", reason: "r", message });
    `;
    expect(scanTypeScript("supabase/functions/x/index.ts", fonte).logSemMensagem).toBe(2);
  });
});
