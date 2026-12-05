import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  "supabase/migrations/20260830141226_terminalize_legacy_unlinked_voice_jobs.sql",
  "utf8",
);

describe("legacy voice backlog terminalization", () => {
  it("closes only pre-cutover incomplete UAZAPI receipts without replaying them", () => {
    expect(migration).toContain("set state = 'skipped'");
    expect(migration).toContain("last_safe_error = 'legacy_unlinked_voice_receipt'");
    expect(migration).toContain("where state = 'captured'");
    expect(migration).toContain("and provider = 'uazapi'");
    expect(migration).toContain("created_at < timestamptz '2026-08-30 00:00:00+00'");
    expect(migration).toContain("incoming_message_id is null");
    expect(migration).toContain("conversation_id is null");
    expect(migration).toContain("agent_id is null");
    expect(migration).toContain("egress_authorization_id is null");
    expect(migration).not.toMatch(
      /eva_voice_claim|provider_message_reference\s*=|attempt_count\s*=\s*attempt_count\s*\+/,
    );
  });
});
