import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260829221741_expose_reactive_reply_scope_service_adapter.sql";

describe("reactive reply scope service adapter", () => {
  it("exposes the private reservation only to service_role with invoker rights", async () => {
    const source = (await readFile(migrationPath, "utf8")).toLowerCase();

    expect(source).toContain(
      "create or replace function public.eva_reserve_whatsapp_agent_reply_scope",
    );
    expect(source).toContain("private.eva_reserve_whatsapp_agent_reply_scope");
    expect(source).toContain("security invoker");
    expect(source).toContain("set search_path = ''");
    expect(source).toContain("from public, anon, authenticated");
    expect(source).toContain("to service_role");
    expect(source).not.toContain("security definer");
  });
});
