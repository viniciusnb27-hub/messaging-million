import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { createRequire } from "node:module";
import test from "node:test";

// Resolve through the actual production dependency chain, not a test-only copy.
const projectRequire = createRequire(import.meta.url);
const sdkRequire = createRequire(
  projectRequire.resolve("@modelcontextprotocol/sdk/server/index.js"),
);
const ajvRequire = createRequire(sdkRequire.resolve("ajv"));
const uri = ajvRequire("fast-uri");
const Ajv = sdkRequire("ajv");
const read = (path) => readFileSync(new URL(`../${path}`, import.meta.url), "utf8");

test("all package-manager authorities pin the patched production parser", () => {
  assert.equal(ajvRequire("fast-uri/package.json").version, "3.1.7");
  assert.equal(JSON.parse(read("package.json")).overrides["fast-uri"], "3.1.7");
  assert.equal(JSON.parse(read("deno.lock")).workspace.packageJson.overrides["fast-uri"], "3.1.7");
  assert.match(read("pnpm-workspace.yaml"), /fast-uri: 3\.1\.7/);
  assert.match(read("pnpm-lock.yaml"), /fast-uri@3\.1\.7:/);
  assert.match(read("bun.lock"), /"fast-uri": \["fast-uri@3\.1\.7"/);
  for (const path of ["pnpm-lock.yaml", "bun.lock"])
    assert.doesNotMatch(read(path), /fast-uri(?:@|"?: ?"?)3\.1\.[56]\b/);
});

// Maintainer PoCs: GHSA-f65p-4m7j-42xc, GHSA-jqff-g426-hqxp and
// GHSA-fph4-wmhf-6fwf. No URL is fetched; this exercises parsing only.
for (const value of [
  "http://[::not-valid]/private",
  "http://[fc00::not-hex]/private",
  "http://[fe80::not-hex]/private",
  "%2f%2fevil.example:/pwn",
  "%u002f%u002fevil.example:/pwn",
  "http://%256c%256f%2563%2561%256c%2568%256f%2573%2574/",
]) {
  test(`rejects malformed or ambiguously encoded authority: ${value}`, () => {
    assert.ok(uri.parse(value).error);
    assert.equal(uri.normalize(value), value);
  });
}

test("scheme-relative IDN resolution canonicalizes the effective host", () => {
  assert.equal(
    uri.resolve("https://example.com/", "//bücher.example/"),
    "https://xn--bcher-kva.example/",
  );
});

test("ordinary URI and AJV schema references preserve legitimate validation", () => {
  const value = "https://example.com/schema.json#/$defs/address";
  assert.equal(uri.normalize(value), value);
  assert.equal(uri.parse(value).error, undefined);
  const validate = new Ajv().compile({
    $id: "https://example.com/schema.json",
    type: "object",
    properties: { name: { $ref: "#/$defs/name" } },
    required: ["name"],
    $defs: { name: { type: "string" } },
  });
  assert.equal(validate({ name: "eva" }), true);
  assert.equal(validate({ name: 3 }), false);
});
