import { readFile } from "node:fs/promises";
import { describe, expect, it } from "vitest";

const migrationPath =
  "supabase/migrations/20260829222150_pin_reactive_sales_flow_to_conversation.sql";

describe("reactive sales flow conversation scope", () => {
  it("pins both claim and provider reservation to the selected conversation", async () => {
    const source = (await readFile(migrationPath, "utf8")).toLowerCase();

    expect(source).toContain("add column if not exists conversation_id uuid");
    expect(source).toContain(
      "scope.conversation_id is null or scope.conversation_id = p_conversation_id",
    );
    expect(source).toContain(
      "scope.conversation_id is null or scope.conversation_id = job.conversation_id",
    );
    expect(source).toContain("for update of scope");
    expect(source).toContain("used_attempts = used_attempts + 1");
    expect(source).toContain("used_attempts < max_attempts");
  });
});
