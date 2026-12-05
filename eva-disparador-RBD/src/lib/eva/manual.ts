// "Manual da EVA": the guided handbook for the C-Level (EVA Flow). The text
// lives in docs/manual/*.md, one chapter per file, ordered by the number in
// the file name. Adding a chapter is adding a file: this module picks it up at
// build time, so the screen never depends on GitHub or any other service.
//
// Each file starts with a small front matter block:
//
//   ---
//   titulo: Comece aqui
//   resumo: Uma frase para o menu.
//   icone: compass
//   tipo: perguntas        (optional; "perguntas" renders ### items as accordions)
//   ---
//
// Besides plain Markdown and pipe tables, the body may use these blocks:
//
//   ```mermaid      flowchart drawn as SVG (see manual-flowchart.ts)
//   ```produtos     product cards, entries separated by a line with ---
//   ```jornada      timeline, one step per line: Etapa | Quem | O que acontece
//   ```pendencias   every "> [!PENDENTE]" note of the manual, collected
//   ```status-cartoes / ```status-tabela / ```regras <secao>   commercial rules (see commercial-rules.ts)
//   > [!PENDENTE]   decision that only the owner can make (also ATENCAO, DICA)
import { splitCompanyDocTables, type CompanyDocSegment } from "@/lib/eva/company-docs";

export const MANUAL_PATH = "/sistema/manual";
export const MANUAL_GITHUB_URL =
  "https://github.com/YattaTecnologiaTI/eva-disparador/tree/main/docs/manual";

const MANUAL_FILES = import.meta.glob("../../../docs/manual/*.md", {
  query: "?raw",
  import: "default",
  eager: true,
}) as Record<string, string>;

export type ManualCalloutKind = "PENDENTE" | "ATENCAO" | "DICA";

export type ManualProductCard = {
  name: string;
  tagline: string;
  status: string;
  tone: "success" | "warning" | "neutral";
  price: string;
  href: string | null;
  points: string[];
};

export type ManualTimelineStep = { title: string; who: string; text: string };

export type ManualSegment =
  | CompanyDocSegment
  | { kind: "mermaid"; source: string }
  | { kind: "products"; cards: ManualProductCard[] }
  | { kind: "timeline"; steps: ManualTimelineStep[] }
  | { kind: "pending" }
  | { kind: "status-cards" }
  | { kind: "status-table" }
  | { kind: "rules"; section: string }
  | { kind: "callout"; callout: ManualCalloutKind; text: string };

export type ManualSection = {
  /** Anchor of the `##` heading (empty for the text before the first one). */
  id: string;
  title: string;
  /** Plain text used by the search. */
  text: string;
};

export type ManualChapter = {
  slug: string;
  number: number;
  title: string;
  summary: string;
  icon: string;
  kind: "texto" | "perguntas" | "secoes";
  markdown: string;
  sections: ManualSection[];
};

export type ManualPendingDecision = {
  chapterSlug: string;
  chapterTitle: string;
  sectionId: string;
  sectionTitle: string;
  text: string;
};

/** Same anchors as the company docs page: lower case, no accents, dashes. */
export function slugifyHeading(text: string): string {
  return text
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

export function normalizeSearchText(text: string) {
  return text.toLowerCase().normalize("NFD").replace(/[̀-ͯ]/g, "").replace(/\s+/g, " ").trim();
}

function parseFrontMatter(raw: string) {
  const match = /^---\r?\n([\s\S]*?)\r?\n---\r?\n?/.exec(raw);
  const fields: Record<string, string> = {};
  if (!match) return { fields, body: raw };
  for (const line of match[1].split(/\r?\n/)) {
    const pair = /^([a-zA-Z]+):\s*(.*)$/.exec(line.trim());
    if (pair) fields[pair[1].toLowerCase()] = pair[2].trim();
  }
  return { fields, body: raw.slice(match[0].length) };
}

/** Markdown to plain text, good enough for search and snippets. */
export function markdownToPlainText(markdown: string) {
  return markdown
    .replace(/```mermaid\r?\n[\s\S]*?```/g, " ")
    .replace(/^(nome|resumo|estado|tom|preco|link):\s*/gm, "")
    .replace(/```[a-z]*\r?\n/g, "")
    .replace(/```/g, "")
    .replace(/^>\s*\[![A-Z]+\]\s*/gm, "")
    .replace(/!\[[^\]]*\]\([^)]*\)/g, "")
    .replace(/\[([^\]]+)\]\([^)]*\)/g, "$1")
    .replace(/[*_`>#|]/g, " ")
    .replace(/-{3,}/g, " ")
    .replace(/\s+/g, " ")
    .trim();
}

function splitSections(body: string): ManualSection[] {
  const sections: ManualSection[] = [];
  let current: ManualSection & { lines: string[] } = { id: "", title: "", text: "", lines: [] };
  let inFence = false;
  const push = () => {
    const text = markdownToPlainText(current.lines.join("\n"));
    if (current.title || text) sections.push({ id: current.id, title: current.title, text });
  };
  for (const line of body.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) inFence = !inFence;
    const heading = !inFence ? /^##\s+(.+?)\s*$/.exec(line) : null;
    if (heading) {
      push();
      current = { id: slugifyHeading(heading[1]), title: heading[1], text: "", lines: [] };
      continue;
    }
    if (/^#\s/.test(line) && !inFence) continue;
    current.lines.push(line);
  }
  push();
  return sections;
}

function chapterFromFile(path: string, raw: string): ManualChapter {
  const file = path.split("/").pop()!.replace(/\.md$/, "");
  const numbered = /^(\d+)-(.+)$/.exec(file);
  const { fields, body } = parseFrontMatter(raw);
  const heading = /^#\s+(.+)$/m.exec(body)?.[1]?.trim();
  return {
    slug: numbered ? numbered[2] : file,
    number: numbered ? Number(numbered[1]) : 99,
    title: fields.titulo || heading || file,
    summary: fields.resumo ?? "",
    icon: fields.icone ?? "book",
    kind: fields.tipo === "perguntas" || fields.tipo === "secoes" ? fields.tipo : "texto",
    markdown: body.trim(),
    sections: splitSections(body),
  };
}

export const MANUAL_CHAPTERS: readonly ManualChapter[] = Object.entries(MANUAL_FILES)
  .map(([path, raw]) => chapterFromFile(path, raw))
  .sort((a, b) => a.number - b.number || a.slug.localeCompare(b.slug));

export function getManualChapter(slug: string | undefined): ManualChapter | null {
  if (!slug) return MANUAL_CHAPTERS[0] ?? null;
  return MANUAL_CHAPTERS.find((chapter) => chapter.slug === slug) ?? null;
}

export function manualChapterHref(chapter: Pick<ManualChapter, "slug">, sectionId?: string) {
  const base =
    chapter.slug === MANUAL_CHAPTERS[0]?.slug ? MANUAL_PATH : `${MANUAL_PATH}/${chapter.slug}`;
  return sectionId ? `${base}#${sectionId}` : base;
}

/**
 * Links between chapters are written as `jornada-do-cliente.md#secao` (or with
 * the number prefix); links to `../empresa/x.md` open the company docs.
 */
export function resolveManualHref(href: string): string {
  const chapterLink = /^(?:\.\/)?(?:\d+-)?([a-z0-9-]+)\.md(#.*)?$/i.exec(href);
  if (chapterLink) {
    const [, slug, hash = ""] = chapterLink;
    const chapter = MANUAL_CHAPTERS.find((item) => item.slug === slug);
    if (chapter) return `${manualChapterHref(chapter)}${hash}`;
  }
  const companyDoc = /^\.\.\/empresa\/([a-zA-Z0-9-]+)\.md(#.*)?$/.exec(href);
  if (companyDoc) {
    const [, slug, hash = ""] = companyDoc;
    return `${MANUAL_PATH}?aba=documentacao&doc=${slug}${hash}`;
  }
  return href;
}

const CALLOUT = /^>\s*\[!(PENDENTE|ATENCAO|DICA)\]\s*(.*)$/;

function parseCards(source: string): ManualProductCard[] {
  return source
    .split(/^\s*---\s*$/m)
    .map((entry) => {
      const fields: Record<string, string> = {};
      const points: string[] = [];
      for (const line of entry.split(/\r?\n/)) {
        const trimmed = line.trim();
        if (!trimmed) continue;
        if (trimmed.startsWith("- ")) {
          points.push(trimmed.slice(2).trim());
          continue;
        }
        const pair = /^([a-zA-Zçã]+):\s*(.*)$/.exec(trimmed);
        if (pair) fields[pair[1].toLowerCase()] = pair[2].trim();
      }
      const tone = fields.tom === "success" || fields.tom === "warning" ? fields.tom : "neutral";
      return {
        name: fields.nome ?? "",
        tagline: fields.resumo ?? "",
        status: fields.estado ?? "",
        tone,
        price: fields.preco ?? "",
        href: fields.link || null,
        points,
      } satisfies ManualProductCard;
    })
    .filter((card) => card.name);
}

function parseTimeline(source: string): ManualTimelineStep[] {
  return source
    .split(/\r?\n/)
    .map((line) => line.trim())
    .filter(Boolean)
    .map((line) => {
      const [title = "", who = "", ...text] = line.split("|").map((part) => part.trim());
      return { title, who, text: text.join(" | ") };
    })
    .filter((step) => step.title);
}

/**
 * Splits a chapter body into the blocks the page renders. Fenced blocks with
 * a known language and callouts are lifted out; the rest goes through the
 * same table splitter as the company docs.
 */
export function splitManualBlocks(markdown: string): ManualSegment[] {
  const lines = markdown.split(/\r?\n/);
  const segments: ManualSegment[] = [];
  let buffer: string[] = [];
  const flush = () => {
    const text = buffer.join("\n");
    buffer = [];
    if (!text.trim()) return;
    segments.push(
      ...splitCompanyDocTables(text).filter(
        (segment) => segment.kind !== "markdown" || segment.text.trim(),
      ),
    );
  };
  for (let index = 0; index < lines.length; index += 1) {
    const line = lines[index];
    const fence = /^\s*```\s*([a-z-]+)(?:\s+([a-z0-9-]+))?\s*$/.exec(line);
    if (
      fence &&
      [
        "mermaid",
        "produtos",
        "jornada",
        "pendencias",
        "status-cartoes",
        "status-tabela",
        "regras",
      ].includes(fence[1])
    ) {
      const body: string[] = [];
      index += 1;
      while (index < lines.length && !/^\s*```\s*$/.test(lines[index])) {
        body.push(lines[index]);
        index += 1;
      }
      flush();
      const source = body.join("\n");
      if (fence[1] === "mermaid") segments.push({ kind: "mermaid", source });
      if (fence[1] === "produtos") segments.push({ kind: "products", cards: parseCards(source) });
      if (fence[1] === "jornada") segments.push({ kind: "timeline", steps: parseTimeline(source) });
      if (fence[1] === "pendencias") segments.push({ kind: "pending" });
      if (fence[1] === "status-cartoes") segments.push({ kind: "status-cards" });
      if (fence[1] === "status-tabela") segments.push({ kind: "status-table" });
      if (fence[1] === "regras") segments.push({ kind: "rules", section: fence[2] ?? "" });
      continue;
    }
    if (fence || /^\s*```/.test(line)) {
      // Any other fenced block stays Markdown, untouched, until its end.
      buffer.push(line);
      index += 1;
      while (index < lines.length && !/^\s*```\s*$/.test(lines[index])) {
        buffer.push(lines[index]);
        index += 1;
      }
      if (index < lines.length) buffer.push(lines[index]);
      continue;
    }
    const callout = CALLOUT.exec(line);
    if (callout) {
      const text = [callout[2]];
      while (index + 1 < lines.length && /^>/.test(lines[index + 1])) {
        index += 1;
        text.push(lines[index].replace(/^>\s?/, ""));
      }
      flush();
      segments.push({
        kind: "callout",
        callout: callout[1] as ManualCalloutKind,
        text: text.join("\n").trim(),
      });
      continue;
    }
    buffer.push(line);
  }
  flush();
  return segments;
}

/** Every "> [!PENDENTE]" of the manual, with the chapter and section it sits in. */
export function collectPendingDecisions(
  chapters: readonly ManualChapter[] = MANUAL_CHAPTERS,
): ManualPendingDecision[] {
  const decisions: ManualPendingDecision[] = [];
  for (const chapter of chapters) {
    let section = { id: "", title: chapter.title };
    let inFence = false;
    const lines = chapter.markdown.split(/\r?\n/);
    for (let index = 0; index < lines.length; index += 1) {
      const line = lines[index];
      if (/^\s*```/.test(line)) inFence = !inFence;
      if (inFence) continue;
      const heading = /^##\s+(.+?)\s*$/.exec(line);
      if (heading) section = { id: slugifyHeading(heading[1]), title: heading[1] };
      const callout = CALLOUT.exec(line);
      if (!callout || callout[1] !== "PENDENTE") continue;
      const text = [callout[2]];
      while (index + 1 < lines.length && /^>/.test(lines[index + 1])) {
        index += 1;
        text.push(lines[index].replace(/^>\s?/, ""));
      }
      decisions.push({
        chapterSlug: chapter.slug,
        chapterTitle: chapter.title,
        sectionId: section.id,
        sectionTitle: section.title,
        text: text.join(" ").replace(/\s+/g, " ").trim(),
      });
    }
  }
  return decisions;
}

export type ManualSearchResult = {
  chapter: ManualChapter;
  section: ManualSection;
  snippet: string;
  score: number;
};

/** Accent- and case-insensitive search over chapter sections; every word must match. */
export function searchManual(
  query: string,
  chapters: readonly ManualChapter[] = MANUAL_CHAPTERS,
  limit = 20,
): ManualSearchResult[] {
  const words = normalizeSearchText(query)
    .split(" ")
    .filter((word) => word.length >= 2);
  if (!words.length) return [];
  const results: ManualSearchResult[] = [];
  for (const chapter of chapters) {
    for (const section of chapter.sections) {
      const title = normalizeSearchText(`${chapter.title} ${section.title}`);
      const body = normalizeSearchText(section.text);
      if (!words.every((word) => title.includes(word) || body.includes(word))) continue;
      const score = words.reduce(
        (sum, word) =>
          sum +
          (normalizeSearchText(section.title).includes(word) ? 5 : 0) +
          (title.includes(word) ? 2 : 0) +
          (body.includes(word) ? 1 : 0),
        0,
      );
      results.push({ chapter, section, snippet: snippetAround(section.text, words[0]), score });
    }
  }
  return results.sort((a, b) => b.score - a.score).slice(0, limit);
}

function snippetAround(text: string, word: string, radius = 90) {
  const normalized = normalizeSearchText(text);
  // normalizeSearchText keeps length for Latin text after collapsing spaces,
  // which markdownToPlainText already did, so positions line up.
  const at = normalized.indexOf(word);
  if (at < 0) return text.slice(0, radius * 2);
  const start = Math.max(0, at - radius);
  const end = Math.min(text.length, at + word.length + radius);
  return `${start > 0 ? "…" : ""}${text.slice(start, end).trim()}${end < text.length ? "…" : ""}`;
}
