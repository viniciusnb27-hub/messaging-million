import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const source = readFileSync("deploy/infrastructure/llm-node/lead-data-api/server.mjs", "utf8");
const gatewayEnv = readFileSync(
  "deploy/infrastructure/llm-node/lead-data-api/eva-gateway.env.example",
  "utf8",
);
const service = readFileSync(
  "deploy/infrastructure/llm-node/lead-data-api/lead-data-api.service.template",
  "utf8",
);

describe("Lead Data private node API contract", () => {
  it("defaults OFF and exposes only bounded semantic operations", () => {
    expect(source).toContain('MODE = process.env.LEAD_DATA_API_MODE || "OFF"');
    for (const operation of ["overview", "segment.preview", "segment.exact", "sample"]) {
      expect(source).toContain(operation);
    }
    expect(source).not.toContain("SELECT ");
    expect(source).not.toContain("DATABASE_URL");
  });

  it("requires HMAC, timestamp and nonce", () => {
    expect(source).toContain('createHmac("sha256"');
    expect(source).toContain("x-eva-key-id");
    expect(source).toContain("x-eva-timestamp");
    expect(source).toContain("x-eva-nonce");
    expect(source).toContain("x-eva-signature");
    expect(source).toContain("REPLAY_WINDOW_MS = 60_000");
    expect(source).toContain("MAX_NONCES = 10_000");
    expect(source).toContain("server.headersTimeout = 5_000");
  });

  it("keeps the private adapter versioned and tenant-bound", () => {
    expect(source).toContain("ADAPTER_SCHEMA_VERSION = 1");
    expect(source).toContain("value.tenantId !== value.empresaId");
    expect(source).toContain("externalEffects: false");
  });

  it("allowlists and bounds every filter value", () => {
    expect(source).toContain("allowedFilterKeys");
    expect(source).toContain("item.length <= 120");
  });

  it("keeps both promotion sides OFF and the service template uninstalled", () => {
    expect(gatewayEnv).toContain("LEAD_DATA_SOURCE_MODE=OFF");
    expect(gatewayEnv).toContain("LEAD_DATA_NODE_ALLOWED_HOSTS=");
    expect(service).toContain("__INSTALL_DIR__");
    expect(service).not.toContain("systemctl enable");
  });

  it("never claims a postgres adapter before source discovery", () => {
    expect(source).toContain("LEAD_DATA_POSTGRES_ADAPTER_NOT_READY");
    expect(source).toContain('MODE === "FIXTURE"');
    expect(source).toContain("externalEffects: false");
  });
});
