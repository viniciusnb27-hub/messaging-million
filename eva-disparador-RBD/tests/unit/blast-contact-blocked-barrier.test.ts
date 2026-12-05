import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import ts from "typescript";
import { describe, expect, it } from "vitest";

const path = "workers/eva-queue/src/handlers/blast-contact.ts";

async function loadIsContactBlocked() {
  const source = await readFile(resolve(process.cwd(), path), "utf8");
  const start = source.indexOf("async function isContactBlocked");
  const end = source.indexOf("\nasync function ", start + 1);
  expect(start).toBeGreaterThan(-1);
  const output = ts.transpileModule(`${source.slice(start, end)}\nexport { isContactBlocked };`, {
    compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const moduleUrl = `data:text/javascript;base64,${Buffer.from(output).toString("base64")}`;
  return (await import(moduleUrl)).isContactBlocked as (
    db: unknown,
    empresaId: string,
    canonical: string,
    product: string | null,
  ) => Promise<boolean | null>;
}

function dbWith(answers: Record<string, { data?: unknown; error?: { code?: string } | null }>) {
  const calls: string[] = [];
  return {
    calls,
    db: {
      rpc: async (name: string) => {
        calls.push(name);
        const answer = answers[name] ?? { data: null, error: { code: "PGRST202" } };
        return { data: answer.data ?? null, error: answer.error ?? null };
      },
    },
  };
}

describe("worker blast-contact: bloqueio do contato na hora do envio", () => {
  it("bloqueia quando o banco diz que o contato está bloqueado", async () => {
    const check = await loadIsContactBlocked();
    const { db } = dbWith({ eva_whatsapp_contact_blocked_for_product: { data: true } });
    expect(await check(db, "emp", "5511999999999", "telemedicina")).toBe(true);
  });

  it("libera só quando o banco responde exatamente false", async () => {
    const check = await loadIsContactBlocked();
    expect(
      await check(
        dbWith({ eva_whatsapp_contact_blocked_for_product: { data: false } }).db,
        "emp",
        "5511999999999",
        null,
      ),
    ).toBe(false);
    // resposta vazia/inesperada = fail-closed
    expect(
      await check(
        dbWith({ eva_whatsapp_contact_blocked_for_product: { data: null } }).db,
        "emp",
        "5511999999999",
        null,
      ),
    ).toBe(true);
  });

  it("cai na RPC antiga quando a por-produto ainda não existe no banco", async () => {
    const check = await loadIsContactBlocked();
    const { db, calls } = dbWith({ eva_whatsapp_contact_blocked: { data: true } });
    expect(await check(db, "emp", "5511999999999", "telemedicina")).toBe(true);
    expect(calls).toEqual([
      "eva_whatsapp_contact_blocked_for_product",
      "eva_whatsapp_contact_blocked",
    ]);
  });

  it("devolve null (não envia) quando o banco falha", async () => {
    const check = await loadIsContactBlocked();
    const { db } = dbWith({
      eva_whatsapp_contact_blocked_for_product: { error: { code: "XX000" } },
    });
    expect(await check(db, "emp", "5511999999999", null)).toBeNull();
  });

  it("confere o bloqueio antes de qualquer envio ao provedor", async () => {
    const source = await readFile(resolve(process.cwd(), path), "utf8");
    const call = source.indexOf("await isContactBlocked(");
    const send = source.indexOf("beginExternalEffect(input.db", call);
    expect(call).toBeGreaterThan(-1);
    expect(send).toBeGreaterThan(call);
  });
});
