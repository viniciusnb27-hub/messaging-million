import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("conversation learning outcomes migration", () => {
  it("starts disabled and keeps the flag reader service-only", async () => {
    const sql = await read(
      "supabase/migrations/20261031120400_eva_aprendizado_conversas_outcomes.sql",
    );
    expect(sql).toMatch(/'eva\.aprendizado_conversas',\s*false/);
    expect(sql).toContain(
      "grant execute on function public.eva_aprendizado_conversas_enabled(uuid) to service_role",
    );
    expect(sql).toContain(
      "grant execute on function public.eva_conversation_terminal_outcomes_sync(timestamptz, integer) to service_role",
    );
  });

  it("records only terminal labels and makes retries idempotent", async () => {
    const sql = await read(
      "supabase/migrations/20261031120400_eva_aprendizado_conversas_outcomes.sql",
    );
    expect(sql).toContain("interval '48 hours'");
    expect(sql).toContain("c.status = 'transferred'");
    expect(sql).toContain("m.role = 'user'");
    expect(sql).toContain(
      "if not private.eva_chips_flag(new.empresa_id, 'eva.aprendizado_conversas') then",
    );
    expect(sql).toContain("'human_transfer'");
    expect(sql).toContain("'no_response_48h'");
    expect(sql).toContain("on conflict (idempotency_key) do nothing");
    expect(sql).not.toMatch(/insert into public\.conversation_outcomes[\s\S]{0,500}content/i);
  });
});
