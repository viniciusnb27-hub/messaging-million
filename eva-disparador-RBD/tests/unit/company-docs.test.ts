import { readdirSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  COMPANY_DOCS,
  getCompanyDoc,
  resolveCompanyDocHref,
  splitCompanyDocTables,
} from "@/lib/eva/company-docs";

describe("company documentation", () => {
  it("lists every Markdown file in docs/empresa exactly once", () => {
    const files = readdirSync("docs/empresa")
      .filter((name) => name.endsWith(".md"))
      .map((name) => name.replace(/\.md$/, ""))
      .sort();
    const slugs = COMPANY_DOCS.map((doc) => doc.slug).sort();
    expect(slugs).toEqual(files);
    expect(new Set(slugs).size).toBe(slugs.length);
  });

  it("ships non-empty content with a title for each doc", () => {
    for (const doc of COMPANY_DOCS) {
      expect(doc.markdown.trim().startsWith("# "), doc.slug).toBe(true);
      expect(doc.title.length).toBeGreaterThan(0);
    }
  });

  it("only links to docs that exist", () => {
    const slugs = new Set(COMPANY_DOCS.map((doc) => doc.slug));
    for (const doc of COMPANY_DOCS) {
      const links = [...doc.markdown.matchAll(/\]\(([a-zA-Z0-9-]+)\.md(?:#[^)]*)?\)/g)];
      for (const [, slug] of links) {
        expect(slugs.has(slug), `${doc.slug} → ${slug}.md`).toBe(true);
      }
    }
  });

  it("never contains a secret-looking value", () => {
    for (const doc of COMPANY_DOCS) {
      expect(doc.markdown).not.toMatch(/(sk|pk|eyJ)[A-Za-z0-9_-]{24,}/);
      expect(doc.markdown).not.toMatch(/service_role_key\s*[:=]\s*\S{20,}/i);
    }
  });

  it("resolves doc links to the in-app route and leaves other links alone", () => {
    expect(resolveCompanyDocHref("fluxos.md")).toBe("/documentacao/fluxos");
    expect(resolveCompanyDocHref("./glossario.md#eva")).toBe("/documentacao/glossario#eva");
    expect(resolveCompanyDocHref("https://example.com/a.md")).toBe("https://example.com/a.md");
    expect(getCompanyDoc(undefined)?.slug).toBe("README");
    expect(getCompanyDoc("nada")).toBeNull();
  });

  it("splits pipe tables out of the Markdown, keeping code fences intact", () => {
    const markdown = [
      "# Título",
      "",
      "| A | B |",
      "| --- | --- |",
      "| `x \\| y` | **b** |",
      "| c |",
      "",
      "```",
      "| not | a table |",
      "| --- | --- |",
      "```",
    ].join("\n");
    const segments = splitCompanyDocTables(markdown);
    expect(segments.map((segment) => segment.kind)).toEqual(["markdown", "table", "markdown"]);
    const table = segments[1];
    if (table.kind !== "table") throw new Error("expected a table");
    expect(table.header).toEqual(["A", "B"]);
    expect(table.rows).toEqual([
      ["`x | y`", "**b**"],
      ["c", ""],
    ]);
  });
});
