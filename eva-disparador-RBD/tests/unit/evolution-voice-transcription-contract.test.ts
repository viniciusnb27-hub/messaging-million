import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("governed Evolution voice foundation", () => {
  it("removes the legacy provider path and uses only the fake tenant gate", async () => {
    const source = await readProjectFile("supabase/functions/evolution-webhook/index.ts");

    expect(source).toContain("transcribeInboundVoice");
    expect(source).toContain("voiceTranscriptInboxContent");
    expect(source).toContain("eva_admin_feature_flag_status");
    expect(source).toContain("device_empresa_assignments");
    expect(source).not.toContain("getBase64FromMediaMessage");
    expect(source).not.toContain("ai.gateway.lovable.dev");
    expect(source).not.toContain("LOVABLE_API_KEY");
    expect(source).not.toMatch(/fetch\s*\(/);
  });

  it("keeps the new tenant configuration private and default-off", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260815223000_voice_transcription_fake_foundation.sql",
    );

    expect(migration).toContain("private.eva_feature_flag_defaults");
    expect(migration).toContain("'eva.voice_transcription'");
    expect(migration).toContain("false");
    expect(migration).not.toMatch(/storage\.objects|public\s*=\s*true|grant\s+.*authenticated/i);
  });
});
