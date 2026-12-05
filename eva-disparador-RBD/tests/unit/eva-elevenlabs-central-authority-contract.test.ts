import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("ElevenLabs central EVA authority", () => {
  it("uses one EVA platform secret and never accepts a company/franchise key", async () => {
    const [adapter, worker] = await Promise.all([
      readProjectFile("supabase/functions/_shared/elevenlabs-scribe.ts"),
      readProjectFile("supabase/functions/voice-transcription-worker/index.ts"),
    ]);

    expect(adapter).toContain(
      'export const EVA_ELEVENLABS_PLATFORM_SECRET_NAME = "ELEVENLABS_API_KEY"',
    );
    expect(adapter).toContain("evaPlatformApiKey?: string | null");
    expect(worker).toContain("Deno.env.get(EVA_ELEVENLABS_PLATFORM_SECRET_NAME)");
    expect(worker).not.toMatch(/companyApiKey|empresaApiKey|franchiseApiKey|tenantApiKey/);
    expect(worker).not.toMatch(/media_envelopes[\s\S]{0,800}(api_key|apiKey|credential)/i);
  });

  it("keeps empresa/device as isolation, without granting external effects", async () => {
    const [contract, worker, inventory] = await Promise.all([
      readProjectFile("docs/eden/ELEVENLABS-EVA-CENTRAL-AUTHORITY.md"),
      readProjectFile("supabase/functions/voice-transcription-worker/index.ts"),
      readProjectFile("supabase/functions/inventory.extensions.json"),
    ]);

    expect(contract).toContain("uma única credencial");
    expect(contract).toMatch(/exclusivamente\s+para isolamento fechado/);
    expect(contract).toContain("nenhum envio, resposta automática ou efeito externo");
    expect(worker).toContain("p_empresa_id: job.empresa_id");
    expect(worker).toContain("p_device_id: job.device_id");
    expect(worker).not.toMatch(/EXTERNAL_EFFECTS\s*=\s*true|externalEffectsEnabled\s*:\s*true/);
    expect(inventory).toContain("companies/franchises have no ElevenLabs secret");
  });
});
