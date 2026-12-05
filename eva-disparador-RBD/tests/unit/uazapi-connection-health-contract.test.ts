import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("UAZAPI connection-health synchronization contract", () => {
  it("subscribes to connection lifecycle events without enabling a provider action", async () => {
    const provider = await readProjectFile("supabase/functions/_shared/whatsappProvider.ts");

    expect(provider).toContain('"connection"');
    expect(provider).toContain('"connection_update"');
    expect(provider).toContain("never connects an instance or triggers a message send");
  });

  it("records only authenticated, explicit connected or disconnected health", async () => {
    const webhook = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");

    const authentication = webhook.indexOf("requireProviderWebhookAuthentication");
    const connectionBranch = webhook.indexOf("isConnectionEvent(normalizedEvent)");
    expect(authentication).toBeGreaterThan(-1);
    expect(connectionBranch).toBeGreaterThan(authentication);
    expect(webhook).toContain('rpc("record_device_health"');
    expect(webhook).toContain("p_device_id: authenticatedDeviceId");
    expect(webhook).toContain('connectionState === "connected"');
    expect(webhook).toContain('p_circuit_seconds: connectionState === "connected" ? 0 : 60');
    expect(webhook).toContain('reason: "unknown_connection_state"');
    expect(webhook).toContain("body.eventType");
    expect(webhook).toContain("body.type");
    expect(webhook).toContain('"logged-out"');
  });

  it("does not treat unrecognized provider state as healthy", async () => {
    const webhook = await readProjectFile("supabase/functions/uazapi-webhook/index.ts");

    expect(webhook).toContain("return null;");
    expect(webhook).toContain("health_updated: false");
    expect(webhook).not.toContain("p_healthy: true");
  });
});
