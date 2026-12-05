import { existsSync, readFileSync } from "node:fs";
import { join } from "node:path";
import { describe, expect, it } from "vitest";
import { gameAssetManifestSchema } from "./asset-manifest-schema";

function collectPublicAssetPaths(value: unknown, paths: string[] = []) {
  if (typeof value === "string" && value.startsWith("/game/")) paths.push(value);
  else if (Array.isArray(value)) value.forEach((item) => collectPublicAssetPaths(item, paths));
  else if (value && typeof value === "object") Object.values(value).forEach((item) => collectPublicAssetPaths(item, paths));
  return paths;
}

describe("production game asset manifest", () => {
  it("references only assets that exist under public/game", () => {
    const manifestPath = join(process.cwd(), "public", "game", "manifests", "asset-manifest.json");
    const manifest = gameAssetManifestSchema.parse(JSON.parse(readFileSync(manifestPath, "utf8")));
    const missing = collectPublicAssetPaths(manifest)
      .filter((assetPath) => !existsSync(join(process.cwd(), "public", assetPath.slice(1))));

    expect(missing).toEqual([]);
  });
});
