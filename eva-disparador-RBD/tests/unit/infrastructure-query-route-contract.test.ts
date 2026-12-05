import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const route = readFileSync("src/routes/api/infrastructure/index.ts", "utf8");

describe("Infrastructure query route", () => {
  it("is a GET-only, no-store demo boundary", () => {
    expect(route).toContain("GET:");
    expect(route).not.toContain("POST:");
    expect(route).toContain('"cache-control": "no-store"');
    expect(route).toContain('"x-eva-infrastructure-source": "LOCAL_DEMO"');
  });

  it("does not accept target or credential inputs and cannot initiate host effects", () => {
    expect(route).toContain("infrastructure_query_not_supported");
    expect(route).toContain("INFRA_DEMO_NODES");
    expect(route).not.toMatch(/\b(fetch|ssh|exec|spawn)\s*\(/i);
  });
});
