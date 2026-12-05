import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("UAZAPI device recovery contract", () => {
  it("keeps protected credentials when recovering a missing instance token", async () => {
    const source = await readProjectFile("supabase/functions/device-connect/index.ts");

    expect(source).toContain("created = await createInstance(activeDevice)");
    expect(source).not.toContain("created = await createInstance(device)");
  });

  it("records only a redacted connection stage when connection fails", async () => {
    const source = await readProjectFile("supabase/functions/device-connect/index.ts");

    expect(source).toContain('connectionStage = "connect"');
    expect(source).toContain('connectionStage = "configure_webhook"');
    expect(source).toContain('logEvent("device_connect_failed", {');
    expect(source).toContain("stage: connectionStage");
    expect(source).toContain("stage: connectionStage,");
    expect(source).toContain("provider_category: providerError?.category ?? null");
    expect(source).not.toContain("raw: providerError");
  });
});
