import { useEffect, useMemo } from "react";
import ReactMarkdown from "react-markdown";
import { Link, Navigate, useLocation, useParams } from "react-router-dom";
import { BookOpen, ExternalLink } from "lucide-react";
import { GlassCard, PageHeader } from "@/components/eva";
import { cn } from "@/lib/utils";
import {
  COMPANY_DOCS,
  COMPANY_DOCS_GITHUB_URL,
  COMPANY_DOCS_PATH,
  getCompanyDoc,
  resolveCompanyDocHref,
  splitCompanyDocTables,
} from "@/lib/eva/company-docs";
import type { Components } from "react-markdown";

/** Turns a doc slug into the address of that doc, in the screen that shows it. */
export type CompanyDocHref = (slug: string) => string;

/** Standalone route: /documentacao and /documentacao/:slug. */
const standaloneCompanyDocHref: CompanyDocHref = (slug) =>
  slug === "README" ? COMPANY_DOCS_PATH : `${COMPANY_DOCS_PATH}/${slug}`;

/**
 * Company documentation (docs/empresa) rendered inside the CRM. The Markdown
 * is bundled at build time, so the screen never depends on GitHub being
 * reachable; the GitHub link exists for diagrams and editing.
 */
export default function CompanyDocsV11Page() {
  const { slug } = useParams<{ slug?: string }>();
  if (slug && !getCompanyDoc(slug)) return <Navigate to={COMPANY_DOCS_PATH} replace />;

  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="EVA · Sistema"
        title="Documentação da empresa"
        description="Como o Grupo Yatta e a Eva funcionam, para TI, financeiro e diretoria operarem sem depender do dono."
        actions={<CompanyDocsGithubLink />}
      />
      <CompanyDocsPanel slug={slug} docHref={standaloneCompanyDocHref} />
    </div>
  );
}

export function CompanyDocsGithubLink() {
  return (
    <a
      className="inline-flex items-center gap-2 text-sm underline underline-offset-4"
      href={COMPANY_DOCS_GITHUB_URL}
      target="_blank"
      rel="noopener noreferrer"
    >
      <ExternalLink className="size-4" aria-hidden="true" />
      Abrir no GitHub (com diagramas)
    </a>
  );
}

/** The documentation body (index on the left, article on the right), without a page header. */
export function CompanyDocsPanel({ slug, docHref }: { slug?: string; docHref: CompanyDocHref }) {
  const location = useLocation();
  const doc = getCompanyDoc(slug) ?? COMPANY_DOCS[0];
  const components = useMemo(() => buildMarkdownComponents(docHref), [docHref]);

  useEffect(() => {
    if (!location.hash) {
      window.scrollTo({ top: 0 });
      return;
    }
    const target = document.getElementById(decodeURIComponent(location.hash.slice(1)));
    target?.scrollIntoView({ block: "start" });
  }, [doc?.slug, location.hash]);

  if (!doc) return null;

  return (
    <div className="grid gap-6 lg:grid-cols-[260px_minmax(0,1fr)]">
      <nav aria-label="Documentos" className="lg:sticky lg:top-24 lg:self-start">
        <GlassCard className="p-3">
          <ul className="space-y-1">
            {COMPANY_DOCS.map((item) => {
              const active = item.slug === doc.slug;
              return (
                <li key={item.slug}>
                  <Link
                    to={docHref(item.slug)}
                    aria-current={active ? "page" : undefined}
                    className={cn(
                      "flex items-start gap-2 rounded-md px-3 py-2 text-sm transition-colors",
                      active
                        ? "bg-primary/10 font-semibold text-foreground"
                        : "text-muted-foreground hover:bg-muted hover:text-foreground",
                    )}
                  >
                    <BookOpen className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
                    <span>{item.title}</span>
                  </Link>
                </li>
              );
            })}
          </ul>
        </GlassCard>
      </nav>

      <GlassCard className="min-w-0 p-6 sm:p-8">
        <CompanyDocArticle markdown={doc.markdown} components={components} />
      </GlassCard>
    </div>
  );
}

function headingId(children: React.ReactNode): string | undefined {
  const text = Array.isArray(children)
    ? children.map((child) => (typeof child === "string" ? child : "")).join("")
    : typeof children === "string"
      ? children
      : "";
  if (!text) return undefined;
  return text
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "");
}

/** Links to other docs (`/documentacao/x#y`) follow `docHref`, so they stay in the same screen. */
function toAppLink(target: string, docHref: CompanyDocHref): string {
  const match = /^\/documentacao(?:\/([^#]+))?(#.*)?$/.exec(target);
  if (!match) return target;
  const [, slug = "README", hash = ""] = match;
  return `${docHref(slug)}${hash}`;
}

export function CompanyDocArticle({
  markdown,
  docHref = standaloneCompanyDocHref,
  components,
}: {
  markdown: string;
  docHref?: CompanyDocHref;
  components?: Components;
}) {
  const segments = splitCompanyDocTables(markdown);
  const resolved = useMemo(
    () => components ?? buildMarkdownComponents(docHref),
    [components, docHref],
  );
  return (
    <article className="space-y-4 text-sm leading-6 text-foreground sm:text-[0.95rem]">
      {segments.map((segment, index) =>
        segment.kind === "table" ? (
          <div key={index} className="min-w-0 overflow-x-auto">
            <table className="w-full border-collapse text-left text-sm">
              <thead>
                <tr>
                  {segment.header.map((cell, cellIndex) => (
                    <th
                      key={cellIndex}
                      className="border-b border-border px-2 py-1.5 align-top font-semibold"
                    >
                      <InlineMarkdown text={cell} components={resolved} />
                    </th>
                  ))}
                </tr>
              </thead>
              <tbody>
                {segment.rows.map((row, rowIndex) => (
                  <tr key={rowIndex}>
                    {row.map((cell, cellIndex) => (
                      <td
                        key={cellIndex}
                        className="border-b border-border/60 px-2 py-1.5 align-top"
                      >
                        <InlineMarkdown text={cell} components={resolved} />
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        ) : (
          <ReactMarkdown key={index} components={resolved}>
            {segment.text}
          </ReactMarkdown>
        ),
      )}
    </article>
  );
}

/** Markdown inside a table cell: bold, code and links, without a wrapping paragraph. */
function InlineMarkdown({ text, components }: { text: string; components: Components }) {
  if (!text) return null;
  return (
    <ReactMarkdown components={{ ...components, p: ({ children }) => <>{children}</> }}>
      {text}
    </ReactMarkdown>
  );
}

function buildMarkdownComponents(docHref: CompanyDocHref): Components {
  return {
    h1: ({ children }) => (
      <h2 id={headingId(children)} className="text-2xl font-semibold tracking-tight">
        {children}
      </h2>
    ),
    h2: ({ children }) => (
      <h3 id={headingId(children)} className="pt-4 text-lg font-semibold">
        {children}
      </h3>
    ),
    h3: ({ children }) => (
      <h4 id={headingId(children)} className="pt-2 text-base font-semibold">
        {children}
      </h4>
    ),
    p: ({ children }) => <p className="leading-7">{children}</p>,
    ul: ({ children }) => <ul className="list-disc space-y-1 pl-5">{children}</ul>,
    ol: ({ children }) => <ol className="list-decimal space-y-1 pl-5">{children}</ol>,
    a: ({ href, children }) => {
      const target = resolveCompanyDocHref(href ?? "");
      const internal = target.startsWith(COMPANY_DOCS_PATH);
      return internal ? (
        <Link to={toAppLink(target, docHref)} className="underline underline-offset-4">
          {children}
        </Link>
      ) : (
        <a
          href={target}
          className="underline underline-offset-4"
          target="_blank"
          rel="noopener noreferrer"
        >
          {children}
        </a>
      );
    },
    blockquote: ({ children }) => (
      <div role="note" className="rounded-lg border border-border bg-muted p-3">
        {children}
      </div>
    ),
    code: ({ className, children }) => {
      const language = /language-(\w+)/.exec(className ?? "")?.[1];
      if (!language && !String(children).includes("\n")) {
        return <code className="rounded bg-muted px-1 py-0.5 text-[0.85em]">{children}</code>;
      }
      return (
        <div className="space-y-1">
          {language === "mermaid" ? (
            <p className="text-xs text-muted-foreground">
              Diagrama (Mermaid). Abra no GitHub para ver desenhado; abaixo, o mesmo conteúdo em
              texto.
            </p>
          ) : null}
          <pre className="overflow-x-auto rounded-lg bg-muted p-3 text-xs leading-5">
            <code>{children}</code>
          </pre>
        </div>
      );
    },
    pre: ({ children }) => <>{children}</>,
    hr: () => <hr className="border-border" />,
  };
}
