import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("voice transcription durable retry receipt", () => {
  it("keeps only an opaque UAZAPI message reference in the private job", async () => {
    const source = await readProjectFile(
      "supabase/migrations/20260829000200_eva_voice_durable_provider_reference.sql",
    );

    expect(source).toContain("provider_message_reference text");
    expect(source).toContain("provider = 'uazapi'");
    expect(source).toContain("eva_voice_transcription_record_provider_reference");
    expect(source).toContain(
      "revoke all on function private.eva_voice_transcription_record_provider_reference",
    );
    expect(source).not.toMatch(
      /(audio_(bytes|base64|url)|media_(url|bytes|base64)|transcript_text|elevenlabs_api_key|xi-api-key)/i,
    );
  });

  it("does not consume the one authorization before recoverable media or provider failure", async () => {
    const [worker, migration] = await Promise.all([
      readProjectFile("supabase/functions/voice-transcription-worker/index.ts"),
      readProjectFile(
        "supabase/migrations/20260829000200_eva_voice_durable_provider_reference.sql",
      ),
    ]);

    expect(worker.indexOf("await transcribeWithElevenLabs(")).toBeLessThan(
      worker.search(/\.rpc\(\s*"eva_voice_transcription_service_egress_consume"/),
    );
    expect(worker).toContain("durableUazapiEnvelope");
    expect(migration).toContain("authorization_row.expires_at > now()");
  });

  it("exposes a receipt without media, transcript, URL, or secret", async () => {
    const source = await readProjectFile(
      "supabase/migrations/20260829000200_eva_voice_durable_provider_reference.sql",
    );

    expect(source).toContain("eva_voice_transcription_canary_receipt");
    expect(source).toContain("authorization_state text");
    expect(source).toContain("last_error_category text");
    expect(source).toContain(
      "revoke all on function private.eva_voice_transcription_canary_receipt",
    );
  });
});
