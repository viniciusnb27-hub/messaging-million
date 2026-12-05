import {
  AlertTriangle,
  Ban,
  BadgeCheck,
  Gift,
  PauseCircle,
  Sparkles,
  Target,
  Users,
  type LucideIcon,
} from "lucide-react";
import { StatusBadge } from "@/components/eva/primitives";
import { cn } from "@/lib/utils";
import {
  CLIENT_STATUS_CARDS,
  COMMERCIAL_STATE_UPDATED,
  RULE_STATE_LABEL,
  RULE_STATE_TONE,
  rulesOfSection,
  type ClientStatusCard,
  type RuleState,
  type StatusTone,
} from "@/lib/eva/commercial-rules";

// Blocks of the Manual da EVA chapter "Status do cliente e dono do lead":
// status cards, the status → billing / messages / LSX table and the seal list
// of each section. Words come from docs/empresa, seals from
// docs/manual/regras-estado.json.

const STATUS_ICONS: Record<string, LucideIcon> = {
  sparkles: Sparkles,
  gift: Gift,
  "badge-check": BadgeCheck,
  users: Users,
  "alert-triangle": AlertTriangle,
  pause: PauseCircle,
  ban: Ban,
  target: Target,
};

const TONE_CARD: Record<StatusTone, string> = {
  neutral: "border-border/70",
  info: "border-primary/30",
  success: "border-success/30",
  warning: "border-warning/50",
  danger: "border-destructive/40",
};

const TONE_ICON: Record<StatusTone, string> = {
  neutral: "bg-muted text-muted-foreground",
  info: "bg-primary/10 text-primary",
  success: "bg-success/10 text-success",
  warning: "bg-warning/10 text-warning",
  danger: "bg-destructive/10 text-destructive",
};

export function RuleStateSeal({ state, className }: { state: RuleState; className?: string }) {
  return (
    <StatusBadge tone={RULE_STATE_TONE[state]} className={cn("whitespace-nowrap", className)}>
      {RULE_STATE_LABEL[state]}
    </StatusBadge>
  );
}

function StatusCard({ card }: { card: ClientStatusCard }) {
  const Icon = STATUS_ICONS[card.icon] ?? Sparkles;
  return (
    <article
      data-testid={`status-card-${card.id}`}
      className={cn(
        "flex min-w-0 flex-col gap-3 rounded-2xl border bg-gradient-to-br from-background to-muted/40 p-4",
        TONE_CARD[card.tone],
      )}
    >
      <div className="flex items-start justify-between gap-3">
        <div className="flex min-w-0 items-center gap-3">
          <span
            className={cn(
              "flex size-10 shrink-0 items-center justify-center rounded-xl",
              TONE_ICON[card.tone],
            )}
          >
            <Icon className="size-5" aria-hidden="true" />
          </span>
          <h3 className="text-base font-semibold">{card.name}</h3>
        </div>
        <RuleStateSeal state={card.state} className="shrink-0" />
      </div>
      <p className="text-sm">{card.rule}</p>
      <p className="text-sm text-muted-foreground">
        <span className="font-medium text-foreground">Gera: </span>
        {card.generates}
      </p>
      {card.stateNote ? <p className="text-xs text-muted-foreground">{card.stateNote}</p> : null}
    </article>
  );
}

export function StatusCards() {
  return (
    <div className="grid gap-3 sm:grid-cols-2">
      {CLIENT_STATUS_CARDS.map((card) => (
        <StatusCard key={card.id} card={card} />
      ))}
    </div>
  );
}

export function StatusMatrix() {
  return (
    <div data-testid="status-matrix">
      <div className="hidden overflow-hidden rounded-2xl border border-border/70 md:block">
        <table className="w-full border-collapse text-left text-sm">
          <caption className="sr-only">Status, cobrança, mensagens e LSX</caption>
          <thead className="bg-muted/60">
            <tr>
              <th scope="col" className="px-3 py-2 font-semibold">
                Status
              </th>
              <th scope="col" className="px-3 py-2 font-semibold">
                Cobrança
              </th>
              <th scope="col" className="px-3 py-2 font-semibold">
                Mensagens
              </th>
              <th scope="col" className="px-3 py-2 font-semibold">
                LSX
              </th>
            </tr>
          </thead>
          <tbody>
            {CLIENT_STATUS_CARDS.map((card) => (
              <tr key={card.id} className="border-t border-border/60">
                <th scope="row" className="px-3 py-2 align-top font-semibold">
                  {card.name}
                </th>
                <td className="px-3 py-2 align-top">{card.billing}</td>
                <td className="px-3 py-2 align-top">{card.messages}</td>
                <td className="px-3 py-2 align-top">{card.lsx}</td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      <ul className="space-y-2 md:hidden">
        {CLIENT_STATUS_CARDS.map((card) => (
          <li key={card.id} className="rounded-2xl border border-border/70 p-3 text-sm">
            <p className="font-semibold">{card.name}</p>
            <dl className="mt-1 grid grid-cols-[6.5rem_minmax(0,1fr)] gap-x-2 gap-y-1">
              <dt className="text-muted-foreground">Cobrança</dt>
              <dd>{card.billing}</dd>
              <dt className="text-muted-foreground">Mensagens</dt>
              <dd>{card.messages}</dd>
              <dt className="text-muted-foreground">LSX</dt>
              <dd>{card.lsx}</dd>
            </dl>
          </li>
        ))}
      </ul>
    </div>
  );
}

export function RuleList({ section }: { section: string }) {
  const rules = rulesOfSection(section);
  if (!rules.length) return null;
  return (
    <div>
      <ul className="space-y-2" data-testid={`rules-${section}`}>
        {rules.map((rule) => (
          <li
            key={rule.id}
            className="flex flex-col gap-2 rounded-2xl border border-border/70 p-3 sm:flex-row sm:items-center sm:justify-between sm:gap-4"
          >
            <span className="min-w-0 text-sm">
              {rule.title}
              {rule.note ? (
                <span className="block text-xs text-muted-foreground">{rule.note}</span>
              ) : null}
            </span>
            <RuleStateSeal state={rule.state} className="self-start sm:shrink-0" />
          </li>
        ))}
      </ul>
      <p className="mt-2 text-xs text-muted-foreground">
        Selos conferidos em {COMMERCIAL_STATE_UPDATED.split("-").reverse().join("/")}.
      </p>
    </div>
  );
}
