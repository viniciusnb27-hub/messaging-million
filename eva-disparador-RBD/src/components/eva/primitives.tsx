import * as React from "react";
import * as TabsPrimitive from "@radix-ui/react-tabs";
import { AlertTriangle, ArrowRight, Sparkles, TriangleAlert, type LucideIcon } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { evaBrandAssets } from "@/components/eva/assets";
import { cn } from "@/lib/utils";

const toneStyles = {
  neutral: "eva-tone-neutral",
  info: "eva-tone-info",
  success: "eva-tone-success",
  warning: "eva-tone-warning",
  danger: "eva-tone-danger",
} as const;

type SurfaceTone = keyof typeof toneStyles;

export function GlassCard({
  className,
  children,
  as = "section",
}: {
  className?: string;
  children?: React.ReactNode;
  as?: "section" | "article" | "div";
}) {
  const Component = as;

  return (
    <Component className={cn("eva-panel-strong rounded-[1.75rem]", className)}>
      {children}
    </Component>
  );
}

export function StatusBadge({
  tone = "neutral",
  icon,
  children,
  className,
}: {
  tone?: SurfaceTone;
  icon?: React.ReactNode;
  children: React.ReactNode;
  className?: string;
}) {
  return (
    <Badge
      variant="outline"
      className={cn(
        "gap-1.5 rounded-full px-2.5 py-1 text-[0.68rem] font-semibold uppercase tracking-[0.14em]",
        toneStyles[tone],
        className,
      )}
    >
      {icon}
      <span>{children}</span>
    </Badge>
  );
}

export function PageHeader({
  eyebrow,
  title,
  description,
  actions,
  meta,
  className,
}: {
  eyebrow?: string;
  title: string;
  description?: string;
  actions?: React.ReactNode;
  meta?: Array<{ label: string; value: string; tone?: SurfaceTone }>;
  className?: string;
}) {
  return (
    <header
      className={cn("flex flex-col gap-5 lg:flex-row lg:items-end lg:justify-between", className)}
    >
      <div className="max-w-4xl space-y-3">
        {eyebrow ? (
          <p className="text-xs font-semibold uppercase tracking-[0.28em] text-primary/90">
            {eyebrow}
          </p>
        ) : null}
        <div className="space-y-2">
          <h1 className="text-balance text-3xl font-semibold leading-[1.08] tracking-[-0.035em] text-foreground sm:text-4xl xl:text-[2.65rem]">
            {title}
          </h1>
          {description ? (
            <p className="max-w-2xl text-sm leading-6 text-muted-foreground sm:text-base">
              {description}
            </p>
          ) : null}
        </div>
        {meta?.length ? (
          <div className="flex flex-wrap gap-2">
            {meta.map((item) => (
              <StatusBadge key={`${item.label}-${item.value}`} tone={item.tone ?? "neutral"}>
                <span className="inline-flex max-w-full items-baseline gap-1.5">
                  <span className="text-[0.65rem] opacity-70">{item.label}</span>
                  <span className="normal-case font-medium tracking-normal opacity-100">
                    {item.value}
                  </span>
                </span>
              </StatusBadge>
            ))}
          </div>
        ) : null}
      </div>
      {actions ? (
        <div className="flex flex-wrap items-center gap-2 lg:justify-end">{actions}</div>
      ) : null}
    </header>
  );
}

export function MetricCard({
  label,
  value,
  helper,
  icon,
  tone = "neutral",
  delta,
}: {
  label: string;
  value: string | number;
  helper?: string;
  icon: LucideIcon;
  tone?: SurfaceTone;
  delta?: string;
}) {
  const Icon = icon;

  return (
    <GlassCard className="group p-5 transition duration-200 hover:-translate-y-0.5 hover:border-primary/25">
      <div className="flex items-start justify-between gap-3">
        <div className={cn("grid size-11 place-items-center rounded-2xl border", toneStyles[tone])}>
          <Icon className="size-5" aria-hidden="true" />
        </div>
        {delta ? (
          <StatusBadge tone={tone}>{delta}</StatusBadge>
        ) : (
          <span className="mt-1 size-2 rounded-full bg-primary/75 shadow-[0_0_14px_color-mix(in_oklab,var(--primary)_48%,transparent)]" />
        )}
      </div>
      <div className="mt-4 space-y-1">
        <p className="text-sm font-medium text-muted-foreground">{label}</p>
        <p className="text-3xl font-semibold tracking-[-0.04em] text-foreground">{value}</p>
        {helper ? <p className="text-xs leading-5 text-muted-foreground">{helper}</p> : null}
      </div>
    </GlassCard>
  );
}

export function EmptyState({
  title,
  description,
  action,
  icon: Icon = Sparkles,
}: {
  title: string;
  description: string;
  action?: React.ReactNode;
  icon?: LucideIcon;
}) {
  return (
    <GlassCard className="eva-panel-soft border-dashed p-6 sm:p-8">
      <div className="mx-auto flex max-w-xl flex-col items-center text-center">
        <div className="grid size-14 place-items-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
          <Icon className="size-6" aria-hidden="true" />
        </div>
        <h3 className="mt-4 text-xl font-semibold text-foreground">{title}</h3>
        <p className="mt-2 text-sm leading-6 text-muted-foreground">{description}</p>
        {action ? <div className="mt-6">{action}</div> : null}
      </div>
    </GlassCard>
  );
}

export function ErrorState({
  code,
  title,
  description,
  illustration = evaBrandAssets.errorFace,
  actions,
}: {
  code?: string;
  title: string;
  description: string;
  illustration?: string;
  actions?: Array<{
    label: string;
    href?: string;
    onClick?: () => void;
    variant?: "default" | "outline" | "ghost";
  }>;
}) {
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="grid gap-0 lg:grid-cols-[1.08fr_0.92fr]">
        <div className="relative overflow-hidden border-b border-border/70 p-6 sm:p-8 lg:border-b-0 lg:border-r">
          <div className="absolute inset-0 opacity-80 [background:radial-gradient(circle_at_20%_20%,rgba(14,165,233,0.18),transparent_18rem),radial-gradient(circle_at_78%_10%,rgba(16,185,129,0.12),transparent_14rem),linear-gradient(145deg,rgba(255,255,255,0.02),transparent)]" />
          <div className="relative">
            {code ? (
              <StatusBadge tone="danger" icon={<TriangleAlert className="size-3.5" />}>
                {code}
              </StatusBadge>
            ) : null}
            <h1 className="mt-4 text-3xl font-semibold leading-[1.05] tracking-tight text-foreground sm:text-4xl">
              {title}
            </h1>
            <p className="mt-3 max-w-xl text-sm leading-6 text-muted-foreground sm:text-base">
              {description}
            </p>
            {actions?.length ? (
              <div className="mt-6 flex flex-wrap gap-3">
                {actions.map((action) =>
                  action.href ? (
                    <Button key={action.label} asChild variant={action.variant ?? "default"}>
                      <a href={action.href}>
                        {action.label}
                        {action.variant === "default" ? <ArrowRight className="size-4" /> : null}
                      </a>
                    </Button>
                  ) : (
                    <Button
                      key={action.label}
                      variant={action.variant ?? "outline"}
                      onClick={action.onClick}
                    >
                      {action.label}
                    </Button>
                  ),
                )}
              </div>
            ) : null}
          </div>
        </div>
        <div className="flex items-center justify-center p-6 sm:p-8">
          <div className="eva-panel-contrast relative w-full max-w-sm overflow-hidden rounded-[1.75rem] p-5">
            <div className="absolute inset-0 opacity-80 [background:radial-gradient(circle_at_70%_25%,rgba(14,165,233,0.18),transparent_12rem),radial-gradient(circle_at_15%_75%,rgba(16,185,129,0.15),transparent_10rem)]" />
            <div className="relative space-y-4">
              <div className="flex items-center gap-3">
                <div className="eva-icon-surface grid size-12 place-items-center rounded-2xl">
                  <img src={illustration} alt="" className="h-8 w-8 object-contain" />
                </div>
                <div>
                  <p className="text-xs font-semibold uppercase tracking-[0.24em] text-primary/80">
                    EVA
                  </p>
                  <p className="text-sm text-muted-foreground">Suporte da EVA</p>
                </div>
              </div>
              <div className="eva-panel-soft rounded-[1.25rem] p-4">
                <p className="text-xs uppercase tracking-[0.24em] text-muted-foreground">
                  Seus dados estão seguros
                </p>
                <p className="mt-2 text-lg font-semibold text-foreground">Só esta tela falhou.</p>
                <p className="mt-2 text-sm leading-6 text-muted-foreground">
                  O restante da EVA continua funcionando; seus acessos e dados não foram afetados.
                </p>
              </div>
              <div className="grid gap-3 sm:grid-cols-2">
                <div className="eva-chip-surface rounded-[1.1rem] p-3">
                  <p className="text-xs text-muted-foreground">Estado</p>
                  <p className="mt-1 text-sm font-semibold text-foreground">Pode tentar de novo</p>
                </div>
                <div className="eva-chip-surface rounded-[1.1rem] p-3">
                  <p className="text-xs text-muted-foreground">Canal</p>
                  <p className="mt-1 text-sm font-semibold text-foreground">Suporte EVA</p>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </GlassCard>
  );
}

export function ResponsiveDataView({
  title,
  description,
  actions,
  table,
  cards,
  empty,
}: {
  title?: string;
  description?: string;
  actions?: React.ReactNode;
  table: React.ReactNode;
  cards?: React.ReactNode;
  empty?: React.ReactNode;
}) {
  return (
    <section className="space-y-4">
      {title || description || actions ? (
        <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
          <div className="max-w-2xl">
            {title ? <h2 className="text-lg font-semibold text-foreground">{title}</h2> : null}
            {description ? (
              <p className="mt-1 text-sm leading-6 text-muted-foreground">{description}</p>
            ) : null}
          </div>
          {actions ? <div className="flex flex-wrap gap-2">{actions}</div> : null}
        </div>
      ) : null}
      {empty ? (
        empty
      ) : (
        <>
          <div className="md:hidden">{cards ?? table}</div>
          <div className="hidden md:block">{table}</div>
        </>
      )}
    </section>
  );
}

export type SectionTabItem = {
  value: string;
  label: string;
  content: React.ReactNode;
  badge?: string;
};

export function SectionTabs({
  title,
  description,
  tabs,
  defaultValue,
  value,
  onValueChange,
  actions,
  className,
}: {
  title?: string;
  description?: string;
  tabs: SectionTabItem[];
  defaultValue?: string;
  value?: string;
  onValueChange?: (value: string) => void;
  actions?: React.ReactNode;
  className?: string;
}) {
  const firstValue = defaultValue ?? tabs[0]?.value;

  return (
    <GlassCard className={cn("p-4 sm:p-5", className)}>
      {title || description || actions ? (
        <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
          <div className="max-w-2xl">
            {title ? <h2 className="text-lg font-semibold text-foreground">{title}</h2> : null}
            {description ? (
              <p className="mt-1 text-sm leading-6 text-muted-foreground">{description}</p>
            ) : null}
          </div>
          {actions ? <div className="flex flex-wrap gap-2">{actions}</div> : null}
        </div>
      ) : null}
      <TabsPrimitive.Root
        defaultValue={firstValue}
        value={value}
        onValueChange={onValueChange}
        className="mt-4"
      >
        <TabsPrimitive.List className="eva-chip-surface inline-flex h-auto flex-wrap gap-2 rounded-[1.1rem] p-1.5">
          {tabs.map((tab) => (
            <TabsPrimitive.Trigger
              key={tab.value}
              value={tab.value}
              className="inline-flex items-center gap-2 rounded-[0.9rem] px-3 py-2 text-sm font-medium text-muted-foreground transition data-[state=active]:bg-background/86 data-[state=active]:text-foreground"
            >
              {tab.label}
              {tab.badge ? (
                <span className="eva-chip-surface rounded-full px-2 py-0.5 text-[0.7rem] text-muted-foreground">
                  {tab.badge}
                </span>
              ) : null}
            </TabsPrimitive.Trigger>
          ))}
        </TabsPrimitive.List>
        {tabs.map((tab) => (
          <TabsPrimitive.Content key={tab.value} value={tab.value} className="mt-4 outline-none">
            {tab.content}
          </TabsPrimitive.Content>
        ))}
      </TabsPrimitive.Root>
    </GlassCard>
  );
}

export function SurfaceHint({
  icon: Icon = AlertTriangle,
  title,
  description,
}: {
  icon?: LucideIcon;
  title: string;
  description: string;
}) {
  return (
    <div className="eva-panel-soft flex items-start gap-3 rounded-[1.1rem] p-4">
      <div className="eva-icon-surface grid size-10 shrink-0 place-items-center rounded-xl text-primary">
        <Icon className="size-4" aria-hidden="true" />
      </div>
      <div>
        <p className="font-medium text-foreground">{title}</p>
        <p className="mt-1 text-sm leading-6 text-muted-foreground">{description}</p>
      </div>
    </div>
  );
}
