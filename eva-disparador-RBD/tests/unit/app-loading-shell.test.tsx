import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";

describe("app route while the bundle downloads", () => {
  it("server-renders a loading status instead of a blank page", () => {
    const route = readFileSync("src/routes/$.tsx", "utf8");
    expect(route).toContain("<ClientOnly fallback={<AppLoadingShell />}>");
    expect(route).not.toContain("fallback={null}");
    expect(route).toContain('role="status"');
    expect(route).toContain("Carregando…");
  });
});
