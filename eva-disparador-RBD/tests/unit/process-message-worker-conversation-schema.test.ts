import { readdirSync, readFileSync } from "node:fs";
import path from "node:path";
import { describe, expect, it } from "vitest";

const MIGRATIONS_DIR = "supabase/migrations";

// Columns of public.conversations as built by the tracked migrations, i.e. the
// schema PostgREST serves in production. A select naming any other column
// fails the whole query, and the worker then drops the job.
function conversationColumnsFromMigrations(): Set<string> {
  const columns = new Set<string>();
  const files = readdirSync(MIGRATIONS_DIR)
    .filter((file) => file.endsWith(".sql"))
    .sort();

  for (const file of files) {
    const sql = readFileSync(path.join(MIGRATIONS_DIR, file), "utf8").replace(/\r\n/g, "\n");

    const create = sql.match(
      /create table (?:if not exists )?public\.conversations \(([\s\S]*?)\n\);/i,
    );
    if (create) {
      for (const line of create[1].split("\n")) {
        const name = line
          .trim()
          .match(/^([a-z_][a-z0-9_]*)\s+[a-z]/i)?.[1]
          ?.toLowerCase();
        if (name && !["unique", "primary", "constraint", "check", "foreign"].includes(name)) {
          columns.add(name);
        }
      }
    }

    const alters = sql.matchAll(
      /alter table (?:if exists )?(?:only )?public\.conversations\b([^;]*);/gi,
    );
    for (const alter of alters) {
      for (const added of alter[1].matchAll(/add column (?:if not exists )?([a-z_][a-z0-9_]*)/gi)) {
        columns.add(added[1].toLowerCase());
      }
    }
  }
  return columns;
}

function workerConversationSelect(): string[] {
  const worker = readFileSync("supabase/functions/process-message-worker/index.ts", "utf8");
  const select = worker.match(/\.from\("conversations"\)\s*\.select\(\s*"([^"]+)"/);
  expect(select, "worker must load the conversation with an explicit column list").not.toBeNull();
  return (select?.[1] ?? "").split(",").map((column) => column.trim());
}

describe("process-message-worker conversation load", () => {
  it("selects only columns that exist on public.conversations", () => {
    const schema = conversationColumnsFromMigrations();
    expect(schema.has("contact_number")).toBe(true);
    expect(schema.has("empresa_id")).toBe(true);

    const missing = workerConversationSelect().filter((column) => !schema.has(column));
    expect(missing).toEqual([]);
  });

  it("does not read conversation metadata, which production does not have", () => {
    expect(conversationColumnsFromMigrations().has("metadata")).toBe(false);
    expect(workerConversationSelect()).not.toContain("metadata");
  });
});
