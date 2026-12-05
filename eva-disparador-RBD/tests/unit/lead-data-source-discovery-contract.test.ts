import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

const discovery = readFileSync(
  "deploy/infrastructure/llm-node/lead-data-api/discover-source-schema.sh",
  "utf8",
);
const mapping = readFileSync(
  "deploy/infrastructure/llm-node/lead-data-api/SOURCE-SCHEMA-MAPPING.template.yaml",
  "utf8",
);
const adapter = readFileSync(
  "deploy/infrastructure/llm-node/lead-data-api/postgres-adapter-contract.mjs",
  "utf8",
);

describe("Lead Data source discovery contract", () => {
  it("requires a protected DSN and runs discovery read-only", () => {
    expect(discovery).toContain("LEAD_DATA_SOURCE_DSN:?");
    expect(discovery).toContain("begin transaction read only");
    expect(discovery).toContain("rollback;");
    expect(discovery).not.toContain('echo "$LEAD_DATA_SOURCE_DSN"');
  });

  it("keeps every semantic query blocked until mapping evidence exists", () => {
    expect(mapping).toContain("status: DISCOVERY_REQUIRED");
    expect(mapping.match(/BLOCKED_UNTIL_MAPPING/g)).toHaveLength(4);
    expect(mapping).toContain("no_user_sql");
    expect(mapping).toContain("no_clinical_data");
  });

  it("keeps the postgres adapter fail-closed and bounded", () => {
    expect(adapter).toContain("LeadDataPostgresAdapterNotConfigured");
    expect(adapter).toContain('databaseRole: "lead_data_api_ro"');
    expect(adapter).toContain("statementTimeoutMs: LEAD_DATA_QUERY_TIMEOUT_MS");
    expect(adapter).toContain("userProvidedSql: false");
  });
});
