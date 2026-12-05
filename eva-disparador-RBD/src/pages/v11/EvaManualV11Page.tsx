import { Fragment, useEffect, useMemo, useRef, useState, type ReactNode } from "react";
import { createPortal } from "react-dom";
import ReactMarkdown, { type Components } from "react-markdown";
import {
  Link,
  Navigate,
  useLocation,
  useNavigate,
  useParams,
  useSearchParams,
} from "react-router-dom";
import {
  AlertTriangle,
  ArrowLeft,
  ArrowRight,
  BookOpen,
  Boxes,
  CircleHelp,
  Compass,
  Cpu,
  ExternalLink,
  Gauge,
  GraduationCap,
  HandCoins,
  Lightbulb,
  ListChecks,
  MessageCircle,
  Printer,
  Route,
  Search,
  ShieldAlert,
  Stethoscope,
  Utensils,
  Workflow,
  X,
  type LucideIcon,
} from "lucide-react";
import { GlassCard, PageHeader, StatusBadge } from "@/components/eva";
import { ManualFlowchart } from "@/components/eva/ManualFlowchart";
import { RuleList, StatusCards, StatusMatrix } from "@/components/eva/CommercialRulesBlocks";
import { cn } from "@/lib/utils";
import { CompanyDocsGithubLink, CompanyDocsPanel } from "@/pages/v11/CompanyDocsV11Page";
import {
  MANUAL_CHAPTERS,
  MANUAL_GITHUB_URL,
  MANUAL_PATH,
  collectPendingDecisions,
  getManualChapter,
  manualChapterHref,
  normalizeSearchText,
  resolveManualHref,
  searchManual,
  slugifyHeading,
  splitManualBlocks,
  type ManualCalloutKind,
  type ManualChapter,
  type ManualSegment,
} from "@/lib/eva/manual";

const ICONS: Record<string, LucideIcon> = {
  compass: Compass,
  boxes: Boxes,
  stethoscope: Stethoscope,
  route: Route,
  coins: HandCoins,
  message: MessageCircle,
  gauge: Gauge,
  utensils: Utensils,
  workflow: Workflow,
  graduation: GraduationCap,
  cpu: Cpu,
  alert: ShieldAlert,
  help: CircleHelp,
  book: BookOpen,
  checklist: ListChecks,
};

function chapterIcon(chapter: ManualChapter) {
  return ICONS[chapter.icon] ?? BookOpen;
}

function readingMinutes(chapter: ManualChapter) {
  const words = chapter.sections.reduce((sum, section) => sum + section.text.split(" ").length, 0);
  return Math.max(1, Math.round(words / 200));
}

const PENDING = collectPendingDecisions();

type ManualTab = "manual" | "documentacao";

const TABS: readonly { id: ManualTab; label: string }[] = [
  { id: "manual", label: "Manual da Diretoria" },
  { id: "documentacao", label: "Documentação de operação" },
];

/** Address of a company doc inside this screen: ?aba=documentacao&doc=slug. */
function docsTabHref(slug: string) {
  return slug === "README"
    ? `${MANUAL_PATH}?aba=documentacao`
    : `${MANUAL_PATH}?aba=documentacao&doc=${slug}`;
}

/**
 * Manual e documentação (EVA Flow → Sistema EVA). One screen, two tabs: the
 * guided handbook for the C-Level (docs/manual: chapters, search, diagrams,
 * product cards, customer journey, FAQ, print/PDF) and the company's operating
 * documentation (docs/empresa). The tab lives in the ?aba= query string.
 */
export default function EvaManualV11Page() {
  const { capitulo } = useParams<{ capitulo?: string }>();
  const location = useLocation();
  const navigate = useNavigate();
  const [searchParams, setSearchParams] = useSearchParams();
  const tab: ManualTab = searchParams.get("aba") === "documentacao" ? "documentacao" : "manual";
  const docSlug = searchParams.get("doc") ?? undefined;
  const chapter = getManualChapter(capitulo);
  const [query, setQuery] = useState("");
  const [printing, setPrinting] = useState(false);
  const searchRef = useRef<HTMLInputElement>(null);
  const results = useMemo(() => searchManual(query), [query]);
  const searching = normalizeSearchText(query).length >= 2;

  useEffect(() => {
    if (searching || tab !== "manual") return;
    if (!location.hash) {
      window.scrollTo({ top: 0 });
      return;
    }
    const target = document.getElementById(decodeURIComponent(location.hash.slice(1)));
    if (target instanceof HTMLDetailsElement) target.open = true;
    target?.scrollIntoView({ block: "start" });
  }, [chapter?.slug, location.hash, searching, tab]);

  // "/" focuses the search, like most documentation sites.
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      const typing =
        event.target instanceof HTMLElement &&
        (event.target.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(event.target.tagName));
      if (event.key === "/" && !typing) {
        event.preventDefault();
        searchRef.current?.focus();
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  useEffect(() => {
    if (!printing) return;
    const root = document.documentElement;
    root.setAttribute("data-manual-print", "");
    const done = () => {
      root.removeAttribute("data-manual-print");
      setPrinting(false);
    };
    window.addEventListener("afterprint", done, { once: true });
    // Let the portal paint before the print dialog takes a snapshot.
    const timer = window.setTimeout(() => {
      try {
        window.print();
      } finally {
        // Browsers without afterprint (or a blocked dialog) still clean up.
        window.setTimeout(done, 1000);
      }
    }, 50);
    return () => {
      window.clearTimeout(timer);
      window.removeEventListener("afterprint", done);
      root.removeAttribute("data-manual-print");
    };
  }, [printing]);

  if (!chapter) {
    return (
      <Navigate
        to={
          tab === "documentacao"
            ? `${MANUAL_PATH}?aba=documentacao`
            : manualChapterHref(MANUAL_CHAPTERS[0])
        }
        replace
      />
    );
  }

  const index = MANUAL_CHAPTERS.indexOf(chapter);
  const previous = MANUAL_CHAPTERS[index - 1];
  const next = MANUAL_CHAPTERS[index + 1];
  const Icon = chapterIcon(chapter);
  const outline = chapter.sections.filter((section) => section.title);

  const openResult = (href: string) => {
    setQuery("");
    navigate(href);
  };

  const selectTab = (next: ManualTab) => {
    const params = new URLSearchParams(searchParams);
    if (next === "manual") params.delete("aba");
    else params.set("aba", "documentacao");
    params.delete("doc");
    setSearchParams(params);
    window.scrollTo({ top: 0 });
  };

  return (
    <div className="eva-manual space-y-6 pb-12">
      <PageHeader
        eyebrow="EVA Flow · Sistema EVA"
        title="Manual e documentação"
        description={
          tab === "manual"
            ? "Tudo o que a diretoria precisa para tocar a EVA e os produtos sem depender de uma pessoa: regras, dinheiro, fluxos, operação e o que fazer quando algo dá errado."
            : "Como o Grupo Yatta e a Eva funcionam, para TI, financeiro e diretoria operarem sem depender do dono."
        }
        meta={
          tab === "manual"
            ? [
                { label: "Capítulos", value: String(MANUAL_CHAPTERS.length) },
                {
                  label: "Decisões pendentes do dono",
                  value: String(PENDING.length),
                  tone: PENDING.length ? "warning" : "success",
                },
              ]
            : undefined
        }
        actions={
          tab === "manual" ? (
            <button
              type="button"
              onClick={() => setPrinting(true)}
              className="inline-flex items-center gap-2 rounded-full border border-border bg-background px-4 py-2 text-sm font-medium shadow-sm transition-colors hover:bg-muted"
            >
              <Printer className="size-4" aria-hidden="true" />
              Imprimir / PDF
            </button>
          ) : (
            <CompanyDocsGithubLink />
          )
        }
      />

      <div
        role="tablist"
        aria-label="Manual e documentação"
        className="grid grid-cols-2 gap-1 rounded-2xl border border-border bg-muted/50 p-1 sm:inline-grid sm:w-auto"
      >
        {TABS.map((item) => {
          const active = item.id === tab;
          return (
            <button
              key={item.id}
              type="button"
              role="tab"
              id={`manual-tab-${item.id}`}
              aria-selected={active}
              aria-controls="manual-tabpanel"
              onClick={() => selectTab(item.id)}
              className={cn(
                "rounded-xl px-3 py-2 text-center text-sm font-medium transition-colors sm:px-5",
                active
                  ? "bg-background text-foreground shadow-sm"
                  : "text-muted-foreground hover:text-foreground",
              )}
            >
              {item.label}
            </button>
          );
        })}
      </div>

      <div
        role="tabpanel"
        id="manual-tabpanel"
        aria-labelledby={`manual-tab-${tab}`}
        className="min-w-0 space-y-6"
      >
        {tab === "documentacao" ? (
          <CompanyDocsPanel slug={docSlug} docHref={docsTabHref} />
        ) : (
          <>
            <div className="relative">
              <Search
                className="pointer-events-none absolute left-4 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
                aria-hidden="true"
              />
              <input
                ref={searchRef}
                type="search"
                value={query}
                onChange={(event) => setQuery(event.target.value)}
                placeholder="Buscar: multa, comissão, chip, deploy…"
                aria-label="Buscar no manual"
                className="h-12 w-full rounded-2xl border border-border bg-background/80 pl-11 pr-11 text-sm shadow-sm outline-none ring-primary/30 transition focus:ring-4 [&::-webkit-search-cancel-button]:hidden"
              />
              {query ? (
                <button
                  type="button"
                  onClick={() => setQuery("")}
                  aria-label="Limpar busca"
                  className="absolute right-3 top-1/2 -translate-y-1/2 rounded-full p-1 text-muted-foreground hover:bg-muted"
                >
                  <X className="size-4" aria-hidden="true" />
                </button>
              ) : (
                <kbd
                  title="Atalho para buscar"
                  className="pointer-events-none absolute right-4 top-1/2 hidden -translate-y-1/2 rounded-md border border-border px-2 py-0.5 text-xs text-muted-foreground sm:block"
                >
                  /
                </kbd>
              )}
            </div>

            <div className="grid gap-6 lg:grid-cols-[280px_minmax(0,1fr)] xl:grid-cols-[280px_minmax(0,1fr)_220px]">
              <ChapterNav current={chapter} />

              <div className="min-w-0 space-y-6">
                {searching ? (
                  <SearchResults query={query} results={results} onOpen={openResult} />
                ) : (
                  <>
                    <GlassCard className="overflow-hidden p-0">
                      <div className="border-b border-border/60 bg-gradient-to-br from-primary/12 via-primary/5 to-transparent px-6 py-6 sm:px-8">
                        <div className="flex items-start gap-4">
                          <span className="flex size-12 shrink-0 items-center justify-center rounded-2xl bg-primary/15 text-primary">
                            <Icon className="size-6" aria-hidden="true" />
                          </span>
                          <div className="min-w-0 space-y-1">
                            <p className="text-xs font-semibold uppercase tracking-[0.2em] text-muted-foreground">
                              Capítulo {index + 1} de {MANUAL_CHAPTERS.length} ·{" "}
                              {readingMinutes(chapter)} min de leitura
                            </p>
                            <h2 className="text-2xl font-semibold tracking-tight sm:text-3xl">
                              {chapter.title}
                            </h2>
                            {chapter.summary ? (
                              <p className="text-sm text-muted-foreground">{chapter.summary}</p>
                            ) : null}
                          </div>
                        </div>
                      </div>
                      <div className="px-6 py-6 sm:px-8">
                        <ManualArticle chapter={chapter} />
                      </div>
                    </GlassCard>

                    <nav
                      aria-label="Capítulo anterior e próximo"
                      className="grid gap-3 sm:grid-cols-2"
                    >
                      {previous ? (
                        <Link
                          to={manualChapterHref(previous)}
                          className="group rounded-2xl border border-border/70 p-4 transition-colors hover:bg-muted"
                        >
                          <span className="flex items-center gap-1 text-xs text-muted-foreground">
                            <ArrowLeft className="size-3" aria-hidden="true" /> Anterior
                          </span>
                          <span className="font-medium">{previous.title}</span>
                        </Link>
                      ) : (
                        <span />
                      )}
                      {next ? (
                        <Link
                          to={manualChapterHref(next)}
                          className="group rounded-2xl border border-border/70 p-4 text-right transition-colors hover:bg-muted"
                        >
                          <span className="flex items-center justify-end gap-1 text-xs text-muted-foreground">
                            Próximo <ArrowRight className="size-3" aria-hidden="true" />
                          </span>
                          <span className="font-medium">{next.title}</span>
                        </Link>
                      ) : null}
                    </nav>
                  </>
                )}
              </div>

              {!searching && outline.length > 1 ? (
                <aside aria-label="Nesta página" className="hidden xl:block">
                  <div className="sticky top-24 space-y-2 text-sm">
                    <p className="text-xs font-semibold uppercase tracking-[0.2em] text-muted-foreground">
                      Nesta página
                    </p>
                    <ul className="space-y-1 border-l border-border/70">
                      {outline.map((section) => (
                        <li key={section.id}>
                          <a
                            href={`#${section.id}`}
                            className="-ml-px block border-l border-transparent py-0.5 pl-3 text-muted-foreground hover:border-primary hover:text-foreground"
                          >
                            {section.title}
                          </a>
                        </li>
                      ))}
                    </ul>
                  </div>
                </aside>
              ) : null}
            </div>
          </>
        )}
      </div>

      {printing ? createPortal(<ManualPrintView />, document.body) : null}
    </div>
  );
}

function ChapterNav({ current }: { current: ManualChapter }) {
  const list = (
    <ol className="space-y-1">
      {MANUAL_CHAPTERS.map((chapter, index) => {
        const active = chapter.slug === current.slug;
        const ChapterIcon = chapterIcon(chapter);
        return (
          <li key={chapter.slug}>
            <Link
              to={manualChapterHref(chapter)}
              aria-current={active ? "page" : undefined}
              className={cn(
                "flex items-start gap-3 rounded-xl px-3 py-2 text-sm transition-colors",
                active
                  ? "bg-primary/10 font-semibold text-foreground"
                  : "text-muted-foreground hover:bg-muted hover:text-foreground",
              )}
            >
              <ChapterIcon
                className={cn("mt-0.5 size-4 shrink-0", active && "text-primary")}
                aria-hidden="true"
              />
              <span className="min-w-0">
                <span className="mr-1 tabular-nums opacity-60">{index + 1}.</span>
                {chapter.title}
              </span>
            </Link>
          </li>
        );
      })}
    </ol>
  );
  return (
    <nav aria-label="Capítulos do manual" className="lg:sticky lg:top-24 lg:self-start">
      <details className="group rounded-2xl border border-border/70 p-3 lg:hidden">
        <summary className="cursor-pointer select-none text-sm font-semibold">
          Capítulos · {current.title}
        </summary>
        <div className="mt-2">{list}</div>
      </details>
      <GlassCard className="hidden p-3 lg:block">{list}</GlassCard>
    </nav>
  );
}

function highlight(text: string, query: string): ReactNode {
  const words = normalizeSearchText(query)
    .split(" ")
    .filter((word) => word.length >= 2);
  if (!words.length) return text;
  const normalized = normalizeSearchText(text);
  const marks: Array<[number, number]> = [];
  for (const word of words) {
    let from = 0;
    for (;;) {
      const at = normalized.indexOf(word, from);
      if (at < 0) break;
      marks.push([at, at + word.length]);
      from = at + word.length;
    }
  }
  if (!marks.length || normalized.length !== text.length) return text;
  marks.sort((a, b) => a[0] - b[0]);
  const parts: ReactNode[] = [];
  let cursor = 0;
  marks.forEach(([start, end], index) => {
    if (start < cursor) return;
    parts.push(text.slice(cursor, start));
    parts.push(
      <mark key={index} className="rounded bg-warning/30 px-0.5 text-foreground">
        {text.slice(start, end)}
      </mark>,
    );
    cursor = end;
  });
  parts.push(text.slice(cursor));
  return parts;
}

function SearchResults({
  query,
  results,
  onOpen,
}: {
  query: string;
  results: ReturnType<typeof searchManual>;
  onOpen: (href: string) => void;
}) {
  return (
    <GlassCard className="p-6 sm:p-8">
      <h2 className="text-lg font-semibold" aria-live="polite">
        {results.length
          ? `${results.length} ${results.length === 1 ? "resultado" : "resultados"} para “${query}”`
          : `Nada encontrado para “${query}”`}
      </h2>
      {results.length ? (
        <ul className="mt-4 space-y-3">
          {results.map((result) => {
            const href = manualChapterHref(result.chapter, result.section.id || undefined);
            return (
              <li key={`${result.chapter.slug}-${result.section.id}`}>
                <button
                  type="button"
                  onClick={() => onOpen(href)}
                  className="w-full rounded-2xl border border-border/70 p-4 text-left transition-colors hover:bg-muted"
                >
                  <span className="text-xs uppercase tracking-[0.16em] text-muted-foreground">
                    {result.chapter.title}
                  </span>
                  <span className="block font-medium">
                    {highlight(result.section.title || result.chapter.title, query)}
                  </span>
                  <span className="mt-1 block text-sm text-muted-foreground">
                    {highlight(result.snippet, query)}
                  </span>
                </button>
              </li>
            );
          })}
        </ul>
      ) : (
        <p className="mt-2 text-sm text-muted-foreground">
          Tente outra palavra (sem acento também funciona) ou veja o capítulo de perguntas
          frequentes.
        </p>
      )}
    </GlassCard>
  );
}

type QuestionPart =
  | { kind: "blocks"; markdown: string }
  | { kind: "question"; id: string; title: string; markdown: string };

/** In "perguntas" chapters every `### Pergunta` becomes an accordion item. */
function splitQuestions(markdown: string): QuestionPart[] {
  const parts: QuestionPart[] = [];
  let current: QuestionPart = { kind: "blocks", markdown: "" };
  let inFence = false;
  const push = () => {
    if (current.kind === "question" || current.markdown.trim()) parts.push(current);
  };
  for (const line of markdown.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) inFence = !inFence;
    const question = !inFence ? /^###\s+(.+?)\s*$/.exec(line) : null;
    const section = !inFence && /^##?\s/.test(line);
    if (question) {
      push();
      current = {
        kind: "question",
        id: slugifyHeading(question[1]),
        title: question[1],
        markdown: "",
      };
      continue;
    }
    if (section) {
      push();
      current = { kind: "blocks", markdown: `${line}\n` };
      continue;
    }
    current.markdown += `${line}\n`;
  }
  push();
  return parts;
}

type SectionPart = { id: string; title: string; markdown: string };

/** Splits a chapter body at its `##` headings, leaving fenced blocks alone. */
function splitSections(markdown: string): { intro: string; sections: SectionPart[] } {
  const sections: SectionPart[] = [];
  let intro = "";
  let current: SectionPart | null = null;
  let inFence = false;
  for (const line of markdown.split(/\r?\n/)) {
    if (/^\s*```/.test(line)) inFence = !inFence;
    const heading = !inFence ? /^##\s+(.+?)\s*$/.exec(line) : null;
    if (heading) {
      current = { id: slugifyHeading(heading[1]), title: heading[1], markdown: "" };
      sections.push(current);
      continue;
    }
    if (current) current.markdown += `${line}\n`;
    else intro += `${line}\n`;
  }
  return { intro, sections };
}

/**
 * Chapters with `tipo: secoes`: every `##` section is an accordion. All open
 * on desktop (and in print); on a phone only the first one starts open.
 */
function CollapsibleSections({ markdown, print }: { markdown: string; print: boolean }) {
  const { intro, sections } = useMemo(() => splitSections(markdown), [markdown]);
  const rootRef = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const desktop = window.matchMedia?.("(min-width: 1024px)").matches ?? false;
    const items = rootRef.current?.querySelectorAll<HTMLDetailsElement>("details[data-section]");
    items?.forEach((item, position) => {
      item.open = desktop || position === 0;
    });
    const hash = decodeURIComponent(window.location.hash.slice(1));
    const target = hash ? document.getElementById(hash) : null;
    if (target instanceof HTMLDetailsElement) target.open = true;
  }, [markdown]);
  return (
    <div ref={rootRef} className="space-y-4">
      <ManualBlocks markdown={intro} print={print} />
      {sections.map((section) => (
        <details
          key={section.id}
          id={section.id}
          data-section
          open={print}
          className="group scroll-mt-24 rounded-2xl border border-border/70 bg-background/50 px-4 py-3 open:bg-muted/30"
        >
          <summary className="flex min-h-11 cursor-pointer select-none list-none items-center justify-between gap-3 text-lg font-semibold">
            <h3 className="text-lg font-semibold">{section.title}</h3>
            <ArrowRight
              className="size-4 shrink-0 transition-transform group-open:rotate-90"
              aria-hidden="true"
            />
          </summary>
          <div className="pt-3">
            <ManualBlocks markdown={section.markdown} print={print} />
          </div>
        </details>
      ))}
    </div>
  );
}

function ManualArticle({ chapter, print = false }: { chapter: ManualChapter; print?: boolean }) {
  // The chapter title is already shown in the header card.
  const body = chapter.markdown.replace(/^#\s+.+\r?\n/, "");
  if (chapter.kind === "secoes") return <CollapsibleSections markdown={body} print={print} />;
  if (chapter.kind !== "perguntas") return <ManualBlocks markdown={body} print={print} />;
  return (
    <div className="space-y-3">
      {splitQuestions(body).map((part, index) =>
        part.kind === "blocks" ? (
          <ManualBlocks key={index} markdown={part.markdown} print={print} />
        ) : (
          <details
            key={index}
            id={part.id}
            open={print}
            className="group scroll-mt-24 rounded-2xl border border-border/70 bg-background/50 px-4 py-3 open:bg-muted/40"
          >
            <summary className="flex cursor-pointer select-none list-none items-start justify-between gap-3 font-medium">
              <span>{part.title}</span>
              <ArrowRight
                className="mt-1 size-4 shrink-0 transition-transform group-open:rotate-90"
                aria-hidden="true"
              />
            </summary>
            <div className="pt-3">
              <ManualBlocks markdown={part.markdown} print={print} />
            </div>
          </details>
        ),
      )}
    </div>
  );
}

const CALLOUTS: Record<
  ManualCalloutKind,
  { label: string; icon: LucideIcon; className: string; iconClassName: string }
> = {
  PENDENTE: {
    label: "Decisão pendente do dono",
    icon: AlertTriangle,
    className: "border-warning/50 bg-warning/10",
    iconClassName: "text-warning",
  },
  ATENCAO: {
    label: "Atenção",
    icon: ShieldAlert,
    className: "border-destructive/40 bg-destructive/5",
    iconClassName: "text-destructive",
  },
  DICA: {
    label: "Dica",
    icon: Lightbulb,
    className: "border-primary/30 bg-primary/5",
    iconClassName: "text-primary",
  },
};

function ManualBlocks({ markdown, print = false }: { markdown: string; print?: boolean }) {
  const segments = splitManualBlocks(markdown);
  return (
    <div className="space-y-4 text-sm leading-7 text-foreground sm:text-[0.95rem]">
      {segments.map((segment, index) => (
        <ManualSegmentView key={index} segment={segment} print={print} />
      ))}
    </div>
  );
}

function ManualSegmentView({ segment, print }: { segment: ManualSegment; print: boolean }) {
  switch (segment.kind) {
    case "mermaid":
      return <ManualFlowchart source={segment.source} />;
    case "products":
      return (
        <div className="grid gap-4 md:grid-cols-2">
          {segment.cards.map((card) => (
            <article
              key={card.name}
              className="eva-manual-card flex flex-col gap-3 rounded-2xl border border-border/70 bg-gradient-to-br from-background to-muted/40 p-5"
            >
              <div className="flex items-start justify-between gap-3">
                <div>
                  <h3 className="text-lg font-semibold">{card.name}</h3>
                  <p className="text-sm text-muted-foreground">{card.tagline}</p>
                </div>
                {card.status ? (
                  <StatusBadge tone={card.tone} className="shrink-0 whitespace-nowrap">
                    {card.status}
                  </StatusBadge>
                ) : null}
              </div>
              {card.price ? (
                <p className="rounded-xl bg-primary/8 px-3 py-2 text-sm font-medium">
                  <InlineMarkdown text={card.price} />
                </p>
              ) : null}
              <ul className="space-y-1 text-sm">
                {card.points.map((point, index) => (
                  <li key={index} className="flex gap-2">
                    <span className="mt-2 size-1.5 shrink-0 rounded-full bg-primary" />
                    <span>
                      <InlineMarkdown text={point} />
                    </span>
                  </li>
                ))}
              </ul>
              {card.href && !print ? (
                <Link
                  to={card.href}
                  className="mt-auto inline-flex items-center gap-1 text-sm font-medium text-primary underline-offset-4 hover:underline"
                >
                  Abrir na EVA <ArrowRight className="size-3.5" aria-hidden="true" />
                </Link>
              ) : null}
            </article>
          ))}
        </div>
      );
    case "timeline":
      return (
        <ol className="relative space-y-0 border-l-2 border-primary/25 pl-6">
          {segment.steps.map((step, index) => (
            <li key={index} className="relative pb-6 last:pb-0">
              <span className="absolute -left-[2.1rem] flex size-7 items-center justify-center rounded-full border-2 border-primary/40 bg-background text-xs font-semibold tabular-nums text-primary">
                {index + 1}
              </span>
              <div className="flex flex-wrap items-baseline gap-x-3 gap-y-1">
                <h3 className="font-semibold">{step.title}</h3>
                {step.who ? (
                  <span className="rounded-full bg-muted px-2 py-0.5 text-xs text-muted-foreground">
                    {step.who}
                  </span>
                ) : null}
              </div>
              <p className="text-sm text-muted-foreground">
                <InlineMarkdown text={step.text} />
              </p>
            </li>
          ))}
        </ol>
      );
    case "status-cards":
      return <StatusCards />;
    case "status-table":
      return <StatusMatrix />;
    case "rules":
      return <RuleList section={segment.section} />;
    case "pending":
      return <PendingDecisionsList print={print} />;
    case "callout": {
      const style = CALLOUTS[segment.callout];
      const CalloutIcon = style.icon;
      return (
        <div role="note" className={cn("flex gap-3 rounded-2xl border p-4", style.className)}>
          <CalloutIcon
            className={cn("mt-1 size-4 shrink-0", style.iconClassName)}
            aria-hidden="true"
          />
          <div className="min-w-0 space-y-1">
            <p className="text-xs font-semibold uppercase tracking-[0.16em]">{style.label}</p>
            <ReactMarkdown components={markdownComponents}>{segment.text}</ReactMarkdown>
          </div>
        </div>
      );
    }
    case "table":
      return (
        <div className="min-w-0 overflow-x-auto rounded-2xl border border-border/70">
          <table className="w-full border-collapse text-left text-sm">
            <thead className="bg-muted/60">
              <tr>
                {segment.header.map((cell, index) => (
                  <th key={index} className="px-3 py-2 align-top font-semibold">
                    <InlineMarkdown text={cell} />
                  </th>
                ))}
              </tr>
            </thead>
            <tbody>
              {segment.rows.map((row, rowIndex) => (
                <tr key={rowIndex} className="border-t border-border/60">
                  {row.map((cell, cellIndex) => (
                    <td key={cellIndex} className="px-3 py-2 align-top">
                      <InlineMarkdown text={cell} />
                    </td>
                  ))}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      );
    default:
      return <ReactMarkdown components={markdownComponents}>{segment.text}</ReactMarkdown>;
  }
}

function PendingDecisionsList({ print }: { print: boolean }) {
  const byChapter = new Map<string, typeof PENDING>();
  for (const item of PENDING) {
    if (item.chapterSlug === "decisoes-pendentes") continue;
    byChapter.set(item.chapterSlug, [...(byChapter.get(item.chapterSlug) ?? []), item]);
  }
  return (
    <div className="space-y-5">
      {[...byChapter.entries()].map(([slug, items]) => (
        <section key={slug} className="space-y-2">
          <h3 className="font-semibold">{items[0].chapterTitle}</h3>
          <ol className="space-y-2">
            {items.map((item, index) => (
              <li
                key={index}
                className="flex gap-3 rounded-2xl border border-warning/40 bg-warning/5 p-3 text-sm"
              >
                <AlertTriangle className="mt-1 size-4 shrink-0 text-warning" aria-hidden="true" />
                <div className="min-w-0">
                  <InlineMarkdown text={item.text} />
                  {print ? null : (
                    <Link
                      to={manualChapterHref({ slug }, item.sectionId || undefined)}
                      className="mt-1 block text-xs text-muted-foreground underline underline-offset-4"
                    >
                      {item.sectionTitle}
                    </Link>
                  )}
                </div>
              </li>
            ))}
          </ol>
        </section>
      ))}
    </div>
  );
}

function ManualPrintView() {
  const today = new Date().toLocaleDateString("pt-BR");
  return (
    <div className="eva-manual-print" data-testid="manual-print">
      <section className="eva-manual-print-cover">
        <p className="text-sm uppercase tracking-[0.3em]">Grupo Yatta · EVA Flow</p>
        <h1 className="mt-4 text-5xl font-semibold">Manual da EVA</h1>
        <p className="mt-4 max-w-xl text-lg">
          Como a EVA e os produtos funcionam, para a diretoria operar sem depender de uma pessoa.
        </p>
        <p className="mt-10 text-sm">
          Impresso em {today} a partir de docs/manual. A versão viva fica em Sistema EVA → Manual e
          documentação.
        </p>
        <ol className="mt-10 space-y-1 text-sm">
          {MANUAL_CHAPTERS.map((chapter, index) => (
            <li key={chapter.slug}>
              {index + 1}. {chapter.title}
            </li>
          ))}
        </ol>
      </section>
      {MANUAL_CHAPTERS.map((chapter, index) => (
        <section key={chapter.slug} className="eva-manual-print-chapter">
          <p className="text-xs uppercase tracking-[0.2em]">Capítulo {index + 1}</p>
          <h2 className="mb-4 text-3xl font-semibold">{chapter.title}</h2>
          <ManualArticle chapter={chapter} print />
        </section>
      ))}
    </div>
  );
}

function InlineMarkdown({ text }: { text: string }) {
  if (!text) return null;
  return (
    <ReactMarkdown components={{ ...markdownComponents, p: ({ children }) => <>{children}</> }}>
      {text}
    </ReactMarkdown>
  );
}

function headingText(children: ReactNode): string {
  if (typeof children === "string") return children;
  if (Array.isArray(children)) return children.map(headingText).join("");
  if (children && typeof children === "object" && "props" in children) {
    return headingText((children as { props: { children?: ReactNode } }).props.children);
  }
  return "";
}

function ManualLink({ href, children }: { href?: string; children: ReactNode }) {
  const target = resolveManualHref(href ?? "");
  if (target.startsWith("/")) {
    return (
      <Link to={target} className="font-medium text-primary underline underline-offset-4">
        {children}
      </Link>
    );
  }
  if (target.startsWith("#")) {
    return (
      <a href={target} className="font-medium text-primary underline underline-offset-4">
        {children}
      </a>
    );
  }
  return (
    <a
      href={target}
      className="inline-flex items-center gap-0.5 font-medium text-primary underline underline-offset-4"
      target="_blank"
      rel="noopener noreferrer"
    >
      {children}
      <ExternalLink className="size-3" aria-hidden="true" />
    </a>
  );
}

const markdownComponents: Components = {
  h1: ({ children }) => (
    <h2 id={slugifyHeading(headingText(children))} className="scroll-mt-24 text-2xl font-semibold">
      {children}
    </h2>
  ),
  h2: ({ children }) => (
    <h3
      id={slugifyHeading(headingText(children))}
      className="scroll-mt-24 border-t border-border/60 pt-6 text-xl font-semibold tracking-tight first:border-0 first:pt-0"
    >
      {children}
    </h3>
  ),
  h3: ({ children }) => (
    <h4
      id={slugifyHeading(headingText(children))}
      className="scroll-mt-24 pt-2 text-base font-semibold"
    >
      {children}
    </h4>
  ),
  p: ({ children }) => <p className="leading-7">{children}</p>,
  ul: ({ children }) => (
    <ul className="list-disc space-y-1 pl-5 marker:text-primary">{children}</ul>
  ),
  ol: ({ children }) => <ol className="list-decimal space-y-1 pl-5">{children}</ol>,
  a: ({ href, children }) => <ManualLink href={href}>{children}</ManualLink>,
  strong: ({ children }) => <strong className="font-semibold text-foreground">{children}</strong>,
  blockquote: ({ children }) => (
    <div role="note" className="rounded-2xl border border-border bg-muted/60 p-4">
      {children}
    </div>
  ),
  code: ({ className, children }) => {
    if (!className && !String(children).includes("\n")) {
      return <code className="rounded bg-muted px-1 py-0.5 text-[0.85em]">{children}</code>;
    }
    return (
      <pre className="overflow-x-auto rounded-2xl bg-muted p-4 text-xs leading-5">
        <code>{children}</code>
      </pre>
    );
  },
  pre: ({ children }) => <Fragment>{children}</Fragment>,
  hr: () => <hr className="border-border" />,
};
