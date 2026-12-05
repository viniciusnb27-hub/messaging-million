import { ArrowUpRight, PlugZap } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { INTEGRATION_ICON } from "./integration-icons";
import {
  BADGE_LABEL,
  BADGE_TONE,
  INTEGRATIONS,
  type IntegrationBadge,
} from "@/lib/eva/integrations/integration-catalog";

/** Grupos por tipo: quem usa a Eva para cobrar, falar, emitir nota ou divulgar. */
const GROUPS: readonly { title: string; keys: readonly string[] }[] = [
  { title: "Pagamentos", keys: ["asaas"] },
  { title: "WhatsApp e telefonia", keys: ["uazapi", "whatsapp-oficial", "salvy", "automind"] },
  { title: "Clínica, notas e atendimento", keys: ["lsx", "brasilnfe", "resend", "elevenlabs"] },
  {
    title: "Marketing e captação",
    keys: [
      "meta-lead-ads",
      "meta-pixel",
      "meta-capi",
      "google-ads",
      "landing-pages",
      "site",
      "base-de-leads",
    ],
  },
];

export function IntegrationsGrid({
  badges,
  only,
}: {
  badges: Readonly<Record<string, IntegrationBadge>>;
  /** Mostra só as integrações neste estado (clique no resumo). */
  only?: IntegrationBadge | null;
}) {
  const listed = new Set(GROUPS.flatMap((group) => group.keys));
  const groups = [
    ...GROUPS,
    { title: "Outros", keys: INTEGRATIONS.filter((i) => !listed.has(i.key)).map((i) => i.key) },
  ]
    .map((group) => ({
      title: group.title,
      items: INTEGRATIONS.filter(
        (item) =>
          group.keys.includes(item.key) && (!only || (badges[item.key] ?? "unverified") === only),
      ),
    }))
    .filter((group) => group.items.length > 0);
  return (
    <section aria-label="Integrações" className="space-y-6" data-testid="integrations-grid">
      {groups.map((group) => (
        <div key={group.title} className="space-y-3">
          <h2 className="text-sm font-semibold uppercase tracking-wide text-muted-foreground">
            {group.title}
          </h2>
          <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
            {group.items.map((item) => {
              const Icon = INTEGRATION_ICON[item.key];
              const badge = badges[item.key] ?? "unverified";
              return (
                <Link
                  key={item.key}
                  to={`/integracoes?i=${item.key}`}
                  className="group block h-full rounded-[inherit] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
                  data-testid={`integration-card-${item.key}`}
                >
                  <GlassCard className="flex h-full min-h-36 flex-col p-5 transition group-hover:border-primary/40 group-hover:bg-primary/[0.03]">
                    <div className="flex items-start justify-between gap-3">
                      <div className="flex min-w-0 items-center gap-3">
                        <div className="grid size-10 shrink-0 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
                          <Icon className="size-5" aria-hidden="true" />
                        </div>
                        <h3 className="min-w-0 text-base font-semibold">{item.name}</h3>
                      </div>
                      <ArrowUpRight
                        className="size-4 shrink-0 text-muted-foreground transition group-hover:text-primary"
                        aria-hidden="true"
                      />
                    </div>
                    <p className="mt-3 flex-1 text-sm leading-6 text-muted-foreground">
                      {item.purpose}
                    </p>
                    <StatusBadge tone={BADGE_TONE[badge]} className="mt-4 w-fit">
                      {BADGE_LABEL[badge]}
                    </StatusBadge>
                  </GlassCard>
                </Link>
              );
            })}
          </div>
        </div>
      ))}
    </section>
  );
}

export function VerifyAllBar({
  running,
  summary,
  onVerify,
  disabled,
}: {
  running: boolean;
  summary: string | null;
  onVerify: () => void;
  disabled?: boolean;
}) {
  return (
    <div className="flex flex-col gap-2 sm:items-end" data-testid="verify-all">
      <Button className="min-h-11" onClick={onVerify} disabled={running || disabled}>
        <PlugZap className={running ? "animate-pulse" : undefined} aria-hidden="true" />
        {running ? "Verificando…" : "Verificar tudo"}
      </Button>
      {summary ? (
        <p role="status" className="text-sm text-muted-foreground sm:text-right">
          {summary}
        </p>
      ) : null}
    </div>
  );
}
