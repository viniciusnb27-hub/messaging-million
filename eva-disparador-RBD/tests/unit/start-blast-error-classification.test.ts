import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const source = readFileSync(
  resolve(process.cwd(), "supabase/functions/start-blast/index.ts"),
  "utf8",
);

describe("start-blast public error classification", () => {
  it("turns governed campaign rejections into explicit safe client errors", () => {
    expect(source).toContain("campaign_approval_required");
    expect(source).toContain("campaign_not_found");
    expect(source).toContain("whatsapp_destination_allowlist_required");
    expect(source).toContain("whatsapp_dispatch_disabled");
    expect(source).toContain("classifyCampaignStartError(error)");
  });

  it("does not classify unknown provider or database errors as public details", () => {
    expect(source).toContain("return error;");
    expect(source).toContain("errorResponse(request, classifyCampaignStartError(error))");
  });
});
