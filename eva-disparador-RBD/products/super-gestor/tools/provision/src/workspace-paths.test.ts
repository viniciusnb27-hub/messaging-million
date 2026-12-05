import path from "node:path";
import { describe, expect, it } from "vitest";
import { resolveWorkspacePath, WORKSPACE_ROOT } from "./workspace-paths.js";

describe("workspace paths", () => {
  it("resolves tenant configs from the repository root even when run as a filtered package", () => {
    expect(resolveWorkspacePath("tenants/luto-cruzeiro.json")).toBe(
      path.resolve(WORKSPACE_ROOT, "tenants/luto-cruzeiro.json"),
    );
  });

  it("preserves absolute paths", () => {
    const absolutePath = path.resolve(WORKSPACE_ROOT, "tenants/eva-flow.json");
    expect(resolveWorkspacePath(absolutePath)).toBe(absolutePath);
  });
});
