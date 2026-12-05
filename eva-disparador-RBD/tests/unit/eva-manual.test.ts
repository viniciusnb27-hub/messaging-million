import { existsSync, readdirSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  MANUAL_CHAPTERS,
  MANUAL_PATH,
  collectPendingDecisions,
  getManualChapter,
  manualChapterHref,
  markdownToPlainText,
  resolveManualHref,
  searchManual,
  slugifyHeading,
  splitManualBlocks,
} from "@/lib/eva/manual";
import { layoutFlowchart, parseFlowchart, wrapLabel } from "@/lib/eva/manual-flowchart";

const ICONS = new Set([
  "compass",
  "boxes",
  "stethoscope",
  "route",
  "coins",
  "message",
  "gauge",
  "utensils",
  "workflow",
  "graduation",
  "cpu",
  "alert",
  "help",
  "book",
  "checklist",
]);

/** Every heading anchor a chapter exposes: `##` sections and `###` questions/sub-sections. */
function anchorsOf(markdown: string) {
  const anchors = new Set<string>();
  let inFence = false;
  for (const line of markdown.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) inFence = !inFence;
    const heading = !inFence ? /^#{1,3}\s+(.+?)\s*$/.exec(line) : null;
    if (heading) anchors.add(slugifyHeading(heading[1]));
  }
  return anchors;
}

describe("Manual da EVA content", () => {
  it("loads every Markdown file in docs/manual exactly once, in file-name order", () => {
    const files = readdirSync("docs/manual")
      .filter((name) => name.endsWith(".md"))
      .sort();
    expect(MANUAL_CHAPTERS).toHaveLength(files.length);
    expect(MANUAL_CHAPTERS.map((chapter) => chapter.slug)).toEqual(
      files.map((name) => name.replace(/^\d+-/, "").replace(/\.md$/, "")),
    );
    const slugs = MANUAL_CHAPTERS.map((chapter) => chapter.slug);
    expect(new Set(slugs).size).toBe(slugs.length);
  });

  it("gives every chapter a title, summary, known icon and a single top heading", () => {
    for (const chapter of MANUAL_CHAPTERS) {
      expect(chapter.title.length, chapter.slug).toBeGreaterThan(2);
      expect(chapter.summary.length, chapter.slug).toBeGreaterThan(10);
      expect(ICONS.has(chapter.icon), `${chapter.slug}: ${chapter.icon}`).toBe(true);
      expect(chapter.markdown.startsWith("# "), chapter.slug).toBe(true);
      expect(chapter.markdown.match(/^# /gm), chapter.slug).toHaveLength(1);
    }
  });

  it("only links to chapters, anchors and company docs that exist", () => {
    for (const chapter of MANUAL_CHAPTERS) {
      for (const [, href] of chapter.markdown.matchAll(/\]\(([^)\s]+)\)/g)) {
        if (/^https?:/.test(href)) continue;
        if (href.startsWith("../empresa/")) {
          const file = href.replace(/#.*$/, "").replace("../empresa/", "docs/empresa/");
          expect(existsSync(file), `${chapter.slug} → ${href}`).toBe(true);
          continue;
        }
        if (href.startsWith("/")) continue;
        const resolved = resolveManualHref(href);
        expect(resolved.startsWith(MANUAL_PATH), `${chapter.slug} → ${href}`).toBe(true);
        const [path, hash] = resolved.split("#");
        const target = MANUAL_CHAPTERS.find((item) => manualChapterHref(item) === path);
        expect(target, `${chapter.slug} → ${href}`).toBeTruthy();
        if (hash)
          expect(anchorsOf(target!.markdown).has(hash), `${chapter.slug} → ${href}`).toBe(true);
      }
    }
  });

  it("draws every mermaid block of the manual", () => {
    let diagrams = 0;
    for (const chapter of MANUAL_CHAPTERS) {
      for (const segment of splitManualBlocks(chapter.markdown)) {
        if (segment.kind !== "mermaid") continue;
        diagrams += 1;
        const chart = layoutFlowchart(segment.source);
        expect(chart, `${chapter.slug}:\n${segment.source}`).not.toBeNull();
        const ids = new Set(chart!.nodes.map((node) => node.id));
        expect(chart!.edges.length, chapter.slug).toBeGreaterThan(0);
        for (const edge of chart!.edges) {
          expect(ids.has(edge.from) && ids.has(edge.to)).toBe(true);
          expect(
            edge.label.length,
            `${chapter.slug}: rótulo longo "${edge.label}"`,
          ).toBeLessThanOrEqual(28);
        }
      }
    }
    expect(diagrams).toBeGreaterThanOrEqual(10);
  });

  it("parses product cards and the customer journey", () => {
    const products = splitManualBlocks(getManualChapter("produtos")!.markdown).find(
      (segment) => segment.kind === "products",
    );
    if (products?.kind !== "products") throw new Error("expected product cards");
    expect(products.cards.map((card) => card.name)).toEqual(
      expect.arrayContaining([
        "MobiMedical",
        "MobiPedidos",
        "Cruzeiro Life",
        "GestorFlow",
        "Academy",
      ]),
    );
    for (const card of products.cards) {
      expect(card.status, card.name).not.toBe("");
      expect(card.points.length, card.name).toBeGreaterThan(0);
    }
    const journeys = splitManualBlocks(getManualChapter("jornada-do-cliente")!.markdown).filter(
      (segment) => segment.kind === "timeline",
    );
    expect(journeys).toHaveLength(2);
    for (const journey of journeys) {
      if (journey.kind !== "timeline") continue;
      for (const step of journey.steps) {
        expect(step.who, step.title).not.toBe("");
        expect(step.text, step.title).not.toBe("");
      }
    }
  });

  it("keeps the business rules in sync with the catalogue and the database", () => {
    const text = MANUAL_CHAPTERS.map((chapter) => chapter.markdown).join("\n");
    // MobiMedical (src/lib/eva/mobimedical-patient-catalog-plans.ts, 20261023142100).
    for (const price of [
      "R$ 39,90",
      "R$ 59,90",
      "R$ 89,90",
      "R$ 19,00",
      "R$ 108,90",
      "R$ 127,90",
    ]) {
      expect(text).toContain(price);
    }
    // MobiPedidos (20261023152100) and the Free limit (20261023152200).
    expect(text).toContain("R$ 99,90");
    expect(text).toContain("R$ 199,00");
    expect(text).toContain("50 pedidos");
    expect(text).toContain("MP-ORDER-402-PLAN_LIMIT");
    // LSX table floor and minimum.
    expect(text).toContain("R$ 0,90");
    expect(text).toContain("R$ 3.500");
    // Flags quoted by the manual exist in the migrations with the default it states.
    expect(text).toContain("`eva.patient_plan_withdrawal_period`");
    expect(text).toContain("`eva.contract_fine_collection_retries`");
  });

  it("collects every owner decision still pending, with its section", () => {
    const pending = collectPendingDecisions();
    expect(pending.length).toBeGreaterThanOrEqual(15);
    for (const item of pending) {
      expect(item.text.length).toBeGreaterThan(20);
      expect(item.sectionTitle.length).toBeGreaterThan(0);
    }
    const chapters = new Set(pending.map((item) => item.chapterSlug));
    expect(chapters.has("mobimedical")).toBe(true);
    expect(chapters.has("dinheiro-e-comissoes")).toBe(true);
  });

  it("never contains a secret-looking value", () => {
    for (const chapter of MANUAL_CHAPTERS) {
      expect(chapter.markdown).not.toMatch(/(sk|pk|eyJ)[A-Za-z0-9_-]{24,}/);
      expect(chapter.markdown).not.toMatch(/service_role_key\s*[:=]\s*\S{20,}/i);
      expect(chapter.markdown).not.toMatch(/senha\s*[:=]\s*\S{6,}/i);
    }
  });
});

describe("Manual da EVA helpers", () => {
  it("routes the first chapter to the manual root and the others by slug", () => {
    expect(manualChapterHref(MANUAL_CHAPTERS[0])).toBe(MANUAL_PATH);
    expect(manualChapterHref({ slug: "glossario" }, "x")).toBe(`${MANUAL_PATH}/glossario#x`);
    expect(getManualChapter(undefined)).toBe(MANUAL_CHAPTERS[0]);
    expect(getManualChapter("nada")).toBeNull();
    expect(resolveManualHref("../empresa/fluxos.md#a")).toBe(
      `${MANUAL_PATH}?aba=documentacao&doc=fluxos#a`,
    );
    expect(resolveManualHref("04-dinheiro-e-comissoes.md")).toBe(
      `${MANUAL_PATH}/dinheiro-e-comissoes`,
    );
    expect(resolveManualHref("https://example.com/a.md")).toBe("https://example.com/a.md");
  });

  it("searches without accents and ranks section titles first", () => {
    const comissao = searchManual("comissao clt");
    expect(comissao[0]?.chapter.slug).toBe("dinheiro-e-comissoes");
    expect(searchManual("multa").some((result) => result.chapter.slug === "mobimedical")).toBe(
      true,
    );
    expect(searchManual("x")).toEqual([]);
    expect(searchManual("palavrainexistentezzz")).toEqual([]);
  });

  it("lifts callouts, special blocks and tables out of the Markdown", () => {
    const segments = splitManualBlocks(
      [
        "Texto.",
        "",
        "> [!PENDENTE]",
        "> Decidir **isso**.",
        "",
        "```",
        "> [!DICA] dentro de código não conta",
        "```",
        "",
        "| A | B |",
        "| --- | --- |",
        "| 1 | 2 |",
        "",
        "```jornada",
        "Passo | Quem | Faz algo | com barra",
        "```",
      ].join("\n"),
    );
    expect(segments.map((segment) => segment.kind)).toEqual([
      "markdown",
      "callout",
      "markdown",
      "table",
      "timeline",
    ]);
    const callout = segments[1];
    if (callout.kind !== "callout") throw new Error("expected a callout");
    expect(callout.callout).toBe("PENDENTE");
    expect(callout.text).toBe("Decidir **isso**.");
    const timeline = segments[4];
    if (timeline.kind !== "timeline") throw new Error("expected a timeline");
    expect(timeline.steps[0]).toEqual({
      title: "Passo",
      who: "Quem",
      text: "Faz algo | com barra",
    });
  });

  it("turns Markdown into searchable plain text", () => {
    expect(markdownToPlainText("**Multa** de [30%](x.md) `code`")).toBe("Multa de 30% code");
  });
});

describe("manual flowchart renderer", () => {
  it("reads shapes, chains, groups and both label styles", () => {
    const parsed = parseFlowchart(
      [
        "flowchart LR",
        "  A([Início]) -- sim --> B{Decide?}",
        '  B -->|"não"| C[(Banco)] --> D((Fim))',
        "  B & C -.-> E(Arredondado)",
        "  subgraph ignorado",
        "  end",
        "  %% comentário",
      ].join("\n"),
    );
    expect(parsed?.direction).toBe("LR");
    expect(parsed?.nodes.map((node) => [node.id, node.shape])).toEqual([
      ["A", "stadium"],
      ["B", "decision"],
      ["C", "database"],
      ["D", "circle"],
      ["E", "round"],
    ]);
    expect(
      parsed?.edges.map((edge) => `${edge.from}>${edge.to}:${edge.label}:${edge.style}`),
    ).toEqual(["A>B:sim:solid", "B>C:não:solid", "C>D::solid", "B>E::dotted", "C>E::dotted"]);
  });

  it("ranks nodes by longest path and survives cycles", () => {
    const chart = layoutFlowchart(
      ["flowchart TD", "A --> B", "B --> C", "A --> C", "C -- volta --> B"].join("\n"),
    );
    expect(chart).not.toBeNull();
    const rank = Object.fromEntries(chart!.nodes.map((node) => [node.id, node.rank]));
    expect(rank).toEqual({ A: 0, B: 1, C: 2 });
    const byRank = [...chart!.nodes].sort((a, b) => a.rank - b.rank);
    for (let index = 1; index < byRank.length; index += 1) {
      expect(byRank[index].y).toBeGreaterThan(byRank[index - 1].y);
    }
    for (const node of chart!.nodes) {
      expect(node.x - node.width / 2).toBeGreaterThanOrEqual(0);
      expect(node.x + node.width / 2).toBeLessThanOrEqual(chart!.width);
    }
    expect(chart!.nodes.find((node) => node.id === "A")?.role).toBe("start");
  });

  it("never overlaps two nodes", () => {
    for (const chapter of MANUAL_CHAPTERS) {
      for (const segment of splitManualBlocks(chapter.markdown)) {
        if (segment.kind !== "mermaid") continue;
        const nodes = layoutFlowchart(segment.source)!.nodes;
        for (const a of nodes) {
          for (const b of nodes) {
            if (a === b) continue;
            const apartX = Math.abs(a.x - b.x) >= (a.width + b.width) / 2;
            const apartY = Math.abs(a.y - b.y) >= (a.height + b.height) / 2;
            expect(apartX || apartY, `${chapter.slug}: ${a.id} × ${b.id}`).toBe(true);
          }
        }
      }
    }
  });

  it("rejects what it does not understand and wraps long labels", () => {
    expect(layoutFlowchart("sequenceDiagram\nA->>B: oi")).toBeNull();
    expect(layoutFlowchart("flowchart TD")).toBeNull();
    expect(wrapLabel("uma frase bem comprida para caber numa caixa pequena", 12)).toEqual([
      "uma frase",
      "bem comprida",
      "para caber",
      "numa caixa",
      "pequena",
    ]);
  });
});

describe("manual search text", () => {
  it("leaves diagram source out of the searchable text", () => {
    const text = markdownToPlainText("Antes\n```mermaid\nflowchart TD\nA --> B\n```\nDepois");
    expect(text).toBe("Antes Depois");
    for (const chapter of MANUAL_CHAPTERS) {
      for (const section of chapter.sections) {
        expect(section.text, chapter.slug).not.toMatch(/flowchart (TD|LR)/);
      }
    }
  });
});
