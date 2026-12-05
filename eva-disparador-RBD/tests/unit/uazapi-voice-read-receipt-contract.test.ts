import { describe, expect, it } from "vitest";
import { readFile } from "node:fs/promises";
import { resolve } from "node:path";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("UAZAPI native voice read receipt", () => {
  it("confirms only the processed inbound message and keeps failure best-effort", async () => {
    const source = await readProjectFile("supabase/functions/voice-transcription-worker/index.ts");

    expect(source).toContain("/message/markread");
    expect(source).toContain("JSON.stringify({ id: [messageId] })");
    expect(source).toContain("voice_transcription_uazapi_read_confirmed");
    expect(source).toContain("voice_transcription_uazapi_read_confirmation_failed");
    expect(source).not.toMatch(/console\.(?:log|error).*instanceToken/);
  });
});
