import { readdir, readFile } from "node:fs/promises";
import { join, relative, resolve } from "node:path";
import { describe, expect, it } from "vitest";

// SupabaseClient.rpc reads the PostgREST client from `this.rest`. Copying it to a
// variable without `.bind(supabase)` (or `.call(supabase, ...)`) throws a TypeError
// before any request: the seller commission card, "retirar lead da fila" and the
// conversation reconciliation broke this way in production.
const UNBOUND_RPC_ALIAS = /=\s*supabase\.rpc\s+as\b/;

async function sourceFiles(dir: string): Promise<string[]> {
  const entries = await readdir(dir, { withFileTypes: true });
  const nested = await Promise.all(
    entries.map((entry) => {
      const path = join(dir, entry.name);
      if (entry.isDirectory()) return sourceFiles(path);
      return /\.(ts|tsx)$/.test(entry.name) ? [path] : [];
    }),
  );
  return nested.flat();
}

describe("supabase.rpc receiver", () => {
  it("never copies supabase.rpc without binding the client", async () => {
    const root = resolve(process.cwd(), "src");
    const offenders: string[] = [];
    for (const file of await sourceFiles(root)) {
      const lines = (await readFile(file, "utf8")).split("\n");
      lines.forEach((line, index) => {
        if (!UNBOUND_RPC_ALIAS.test(line)) return;
        // An alias is fine when the very call site restores the receiver.
        const rest = lines.slice(index, index + 12).join("\n");
        if (/rpc\.call\(supabase\b/.test(rest)) return;
        offenders.push(`${relative(process.cwd(), file)}:${index + 1}`);
      });
    }
    expect(offenders).toEqual([]);
  }, 30_000);
});
