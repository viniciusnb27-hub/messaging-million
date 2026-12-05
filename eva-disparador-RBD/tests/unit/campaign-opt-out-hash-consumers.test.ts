import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import ts from "typescript";
import { describe, expect, it, vi } from "vitest";
import { canonicalPhone } from "../../supabase/functions/_shared/phone";

const projectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

type SuppressionCheck = (
  db: unknown,
  scope: unknown,
  contact: Record<string, unknown>,
  canonical?: string,
) => Promise<boolean>;

async function sha256Hex(value: string) {
  const digest = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(value));
  return Array.from(new Uint8Array(digest), (byte) => byte.toString(16).padStart(2, "0")).join("");
}

async function loadSuppressionCheck(
  path: string,
  functionName: "isSuppressed" | "isContactSuppressed",
): Promise<SuppressionCheck> {
  const source = await projectFile(path);
  const hashStart = source.indexOf("async function sha256Hex");
  const hashEnd = source.indexOf("\nfunction ", hashStart + 1);
  const checkStart = source.indexOf(`async function ${functionName}`);
  const checkEnd = source.indexOf("\nasync function ", checkStart + 1);

  if (hashStart < 0 || hashEnd < 0 || checkStart < 0 || checkEnd < 0) {
    throw new Error(`suppression helper not found in ${path}`);
  }

  // Edge Functions use URL imports, so execute only their production suppression
  // helper after TypeScript transpilation. This keeps the behavioral check local.
  const helperSource = [
    `const canonicalPhone = ${canonicalPhone.toString()};`,
    source.slice(hashStart, hashEnd),
    source.slice(checkStart, checkEnd),
    `export { ${functionName} };`,
  ].join("\n");
  const output = ts.transpileModule(helperSource, {
    compilerOptions: { module: ts.ModuleKind.ESNext, target: ts.ScriptTarget.ES2022 },
  }).outputText;
  const moduleUrl = `data:text/javascript;base64,${Buffer.from(output).toString("base64")}`;
  return (await import(moduleUrl))[functionName] as SuppressionCheck;
}

function suppressionDb(suppressed: boolean) {
  const destinationHashes: string[] = [];
  const db = {
    from: vi.fn((table: string) => {
      const query = {
        select: vi.fn(() => query),
        eq: vi.fn((column: string, value: unknown) => {
          if (table === "crm_contact_suppressions" && column === "destination_hash") {
            destinationHashes.push(String(value));
          }
          return query;
        }),
        in: vi.fn(() => query),
        or: vi.fn((expression: string) => {
          const match = expression.match(/destination_hash\.eq\.([0-9a-f]{64})/);
          if (table === "crm_contact_suppressions" && match) destinationHashes.push(match[1]);
          return query;
        }),
        limit: vi.fn(() => query),
        maybeSingle: vi.fn(async () => ({ data: null, error: null })),
        then: (resolveResult: (value: unknown) => unknown) =>
          Promise.resolve({
            data: suppressed ? [{ id: "suppression-1" }] : [],
            count: suppressed ? 1 : 0,
            error: null,
          }).then(resolveResult),
      };
      return query;
    }),
  };
  return { db, destinationHashes };
}

describe("campaign opt-out hash consumers", () => {
  const consumers = [
    {
      name: "queue worker",
      path: "workers/eva-queue/src/handlers/blast-contact.ts",
      functionName: "isSuppressed" as const,
      invoke: (check: SuppressionCheck, db: unknown, contact: Record<string, unknown>) =>
        check(db, "empresa-1", contact, canonicalPhone(String(contact.phone))),
      sink: "dispatchTextThroughProvider",
      destination: "canonical",
    },
    {
      name: "legacy blast processor",
      path: "supabase/functions/blast-processor/index.ts",
      functionName: "isContactSuppressed" as const,
      invoke: (check: SuppressionCheck, db: unknown, contact: Record<string, unknown>) =>
        check(db, { empresa_id: "empresa-1" }, contact, canonicalPhone(String(contact.phone))),
      sink: "sendText",
      destination: "normalizedPhone",
    },
  ];

  it.each(consumers)(
    "blocks a mutable-hash opt-out before $sink in the $name",
    async (consumer) => {
      const check = await loadSuppressionCheck(consumer.path, consumer.functionName);
      const { db, destinationHashes } = suppressionDb(true);
      const provider = vi.fn();
      const contact = {
        id: "contact-1",
        campaign_id: "campaign-1",
        lead_id: null,
        cnpj_digits: null,
        phone: "+55 (11) 99999-9999",
        destination_hash: "0".repeat(64),
      };

      if (!(await consumer.invoke(check, db, contact))) provider();

      const expected = await sha256Hex("5511999999999");
      expect(destinationHashes).toEqual([expected]);
      expect(provider).not.toHaveBeenCalled();
    },
  );

  it.each(consumers)("keeps the legitimate unsuppressed $name path eligible", async (consumer) => {
    const check = await loadSuppressionCheck(consumer.path, consumer.functionName);
    const { db, destinationHashes } = suppressionDb(false);
    const provider = vi.fn();
    const canonical = "5511999999999";
    const contact = {
      id: "contact-1",
      campaign_id: "campaign-1",
      lead_id: null,
      cnpj_digits: null,
      phone: "+55 (11) 99999-9999",
      destination_hash: await sha256Hex(canonical),
    };

    if (!(await consumer.invoke(check, db, contact))) provider();

    expect(destinationHashes).toEqual([await sha256Hex(canonical)]);
    expect(provider).toHaveBeenCalledOnce();
  });

  it.each(consumers)("evaluates $name suppression before its provider sink", async (consumer) => {
    const source = await projectFile(consumer.path);
    const suppressionCall = source.indexOf(
      consumer.functionName === "isSuppressed"
        ? "await isSuppressed("
        : "isContactSuppressed(client",
    );
    const providerCall = source.indexOf(consumer.sink, suppressionCall);

    expect(suppressionCall).toBeGreaterThan(-1);
    expect(providerCall).toBeGreaterThan(suppressionCall);
    expect(source.slice(providerCall, providerCall + 240)).toContain(consumer.destination);
  });
});
