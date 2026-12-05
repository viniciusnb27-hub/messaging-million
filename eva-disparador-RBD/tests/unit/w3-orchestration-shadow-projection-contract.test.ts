import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("W3 orchestration SHADOW conversation projection", () => {
  it("is tenant-scoped, read-only, and preserves the human-control boundary", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827235000_w3_orchestration_shadow_conversation_projection.sql",
    );

    expect(migration).toContain("eva_orchestration_shadow_conversation_snapshot");
    expect(migration).toContain(
      "private.eva_has_capability(p_empresa_id, 'orchestration.read', v_user)",
    );
    expect(migration).toContain("conversation.empresa_id = p_empresa_id");
    expect(migration).toContain("trace.tenant_id = p_empresa_id");
    expect(migration).toContain("HUMAN_TAKEOVER_SUPERSEDES_AI");
    expect(migration).toContain("OBSERVE_SUMMARIZE_SUGGEST_ONLY");
    expect(migration).toContain("'externalEffects', false");
    expect(migration).toContain(
      "revoke all on function public.eva_orchestration_shadow_conversation_snapshot",
    );
    expect(migration).not.toMatch(/\binsert\s+into\b/i);
    expect(migration).not.toMatch(/\bupdate\s+public\b/i);
    expect(migration).not.toMatch(/\bdelete\s+from\b/i);
  });

  it("does not carry content, contacts, or the trace message fingerprint into the read model", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260827235000_w3_orchestration_shadow_conversation_projection.sql",
    );

    expect(migration).not.toMatch(/trace\.message_fingerprint/);
    expect(migration).not.toMatch(/conversation\.contact_number/);
    expect(migration).not.toMatch(/conversation\.contact_name/);
    expect(migration).not.toMatch(/message\.content/);
  });
});
