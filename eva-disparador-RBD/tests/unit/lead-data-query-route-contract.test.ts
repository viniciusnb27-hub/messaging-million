import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
const route = readFileSync("src/routes/api/lead-data/v1/query.ts", "utf8");
describe("Lead Data query route", () => {
  it("is a POST-only same-origin boundary and stays OFF by default", () => {
    expect(route).toContain("POST:");
    expect(route).not.toContain("GET:");
    expect(route).toContain("lead_data_not_enabled");
    expect(route).toContain("lead_data_mode_not_implemented");
    expect(route).toContain('sourceMode !== "NODE_PRIMARY"');
    expect(route).toContain("createLeadDataGatewayResponse");
  });
  it("does not expose a browser-to-Node or SQL transport", () => {
    expect(route).not.toContain("LEAD_DATA_NODE_PRIVATE_URL");
    expect(route).not.toMatch(/\b(sql|supabase|fetch)\b/i);
  });
});
