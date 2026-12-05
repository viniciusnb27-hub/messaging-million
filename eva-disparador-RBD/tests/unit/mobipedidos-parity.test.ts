// @vitest-environment node
import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
// @ts-expect-error módulo .mjs sem tipos
import { portSql } from "../../scripts/mobipedidos/port-mp-migration.mjs";
// @ts-expect-error módulo .mjs sem tipos
import {
  compare,
  evaSurface,
  functionsFromMigrations,
  mpUsage,
  usageFromSource,
  USAGE_FILE,
} from "../../scripts/mobipedidos/rpc-parity.mjs";

// Funções do MP que a EVA não tem de propósito.
const ABSENT_ON_PURPOSE: Record<string, string> = {
  mobipedidos_consume_fake_eva_handoff: "login único: removida em 20261023143200",
  mobipedidos_issue_fake_eva_handoff: "login único: removida em 20261023143200",
  mobipedidos_link_auth_user: "login único: removida em 20261023143200",
  mobipedidos_resolve_sso_context: "login único: removida em 20261023143200",
};

// Citadas no SPA, mas sem chamada direta do navegador.
const SERVER_ONLY: Record<string, string> = {};

describe("porte MP para EVA", () => {
  it("troca schemas e mantém o que é da EVA", () => {
    const { sql } = portSql(
      "select public.orders, internal.x(); alter function public.f() set schema internal; select public.eva_products, storage.objects;",
    );
    expect(sql).toBe(
      "select pedidos.orders, pedidos_private.x(); alter function pedidos.f() set schema pedidos_private; select public.eva_products, storage.objects;",
    );
  });

  it("resolve o usuário pelo perfil da EVA", () => {
    expect(portSql("m.user_id = (select auth.uid()) or auth.uid() is null").sql).toBe(
      "m.user_id = (select pedidos_private.current_user_id()) or pedidos_private.current_user_id() is null",
    );
  });

  it("avisa o que não pode ser portado às cegas", () => {
    const codes = (sql: string) =>
      portSql(sql).warnings.map((warning: { code: string }) => warning.code);
    expect(codes("select internal.mobipedidos_plan_limit_reached(x)")).toEqual([
      "plan_limit_local",
    ]);
    expect(codes("create table internal.mobipedidos_secrets ()")).toEqual([
      "secret_in_table",
      "new_table",
    ]);
    expect(codes("create function internal.mobipedidos_persist_order()")).toEqual([
      "function_owned_by_eva",
    ]);
    expect(codes("select 1")).toEqual([]);
  });
});

describe("leitura de migrations", () => {
  const surface = () =>
    functionsFromMigrations(
      [
        `create or replace function pedidos.a(p_x uuid, p_y text default null) returns void as $$ $$ language sql;
         -- drop function pedidos.a(uuid, text);
         revoke all on function pedidos.a(uuid, text) from public, anon;
         grant execute on function pedidos.a(uuid, text) to authenticated, service_role;
         create function pedidos.b() returns void as $$ $$ language sql;`,
        `alter function pedidos.b() set schema pedidos_private;
         create or replace function pedidos.a(p_x uuid, p_y text default null) returns void as $$ $$ language sql;
         revoke execute on function pedidos.a(uuid, text) from service_role;`,
      ],
      "pedidos",
    );

  it("segue create, grant, revoke e set schema em ordem", () => {
    const result = surface();
    expect([...result.keys()]).toEqual(["a"]);
    expect(result.get("a").args).toEqual([
      { name: "p_x", type: "uuid", optional: false },
      { name: "p_y", type: "text", optional: true },
    ]);
    expect([...result.get("a").grants]).toEqual(["authenticated"]);
  });

  it("acusa RPC faltando, parâmetro errado, sem GRANT e assinatura diferente", () => {
    const usage = {
      rpcs: { a: ["p_x", "p_z"], c: [] },
      functions: { a: ["uuid"], d: [] },
    };
    expect(compare(usage, surface())).toEqual([
      "a: a EVA não tem o parâmetro p_z",
      "a: assinatura diferente (MP uuid; EVA uuid, text)",
      "c: o SPA chama e a EVA não tem",
      "d: existe nas migrations do MP e não na EVA",
    ]);
  });

  it("lê parâmetros do objeto literal do SPA", () => {
    const usage = usageFromSource([
      `await rpc("mobipedidos_x", { p_a: 1, p_b: { c: 2 }, p_d });\nconst n = 'mobipedidos_y';`,
    ]);
    expect([...usage.get("mobipedidos_x")]).toEqual(["p_a", "p_b", "p_d"]);
    expect([...usage.get("mobipedidos_y")]).toEqual([]);
  });
});

describe("paridade com o MobiPedidos", () => {
  const usage = JSON.parse(readFileSync(USAGE_FILE, "utf8"));

  it("tudo que o SPA e as migrations do MP usam existe na EVA", () => {
    expect(
      compare(usage, evaSurface(), { absentOnPurpose: ABSENT_ON_PURPOSE, serverOnly: SERVER_ONLY }),
    ).toEqual([]);
  });

  // Só roda com o repo do MP ao lado: MP_REPO=../pedidosfreemobi pnpm vitest ...
  it.skipIf(!process.env.MP_REPO)("mp-usage.json está em dia com o MP", () => {
    expect(mpUsage(process.env.MP_REPO)).toEqual(usage);
  });
});
