import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("Workflow Studio shadow boundary", () => {
  it("does not expose CANARY or ACTIVE controls in the MobiMedical shadow surface", async () => {
    const page = await readProjectFile("src/pages/v11/WorkflowStudioV11Page.tsx");

    expect(page).toContain('["TESTED", "APPROVED", "SHADOW", "RETIRED"]');
    expect(page).not.toContain('["TESTED", "APPROVED", "SHADOW", "CANARY", "ACTIVE", "RETIRED"]');
    expect(page).toContain('mode: "SHADOW"');
  });
});
