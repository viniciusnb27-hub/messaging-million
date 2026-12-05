import {
  Bot,
  Building2,
  CheckCircle2,
  Goal,
  Smartphone,
  Store,
  UsersRound,
  Wifi,
  type LucideIcon,
} from "lucide-react";
import { useState } from "react";
import { Link } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, MetricCard, PageHeader } from "@/components/eva";
import { SpaceDestinations } from "@/components/eva/HubCardGrid";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  useFinanceBlock,
  usePeopleBlock,
  useTechnologyBlock,
  type OverviewBlock,
} from "@/hooks/useExecutiveOverview";
import { useEmpresaRotulo } from "@/hooks/useEmpresaRotulo";
import { getVisibleSpaceDestinations } from "@/lib/eva/c-level-navigation";
import type { CLevelDestination } from "@/lib/eva/c-level-spaces";
import { DEMO_SCREENS_ENABLED } from "@/lib/eva/demo-screens";
import { useEvaCommand, useEvaOperatingWorkspace } from "@/lib/eva/operating-core";
import { useRevendaManagement } from "@/lib/eva/revenda-client";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents, currentMonthRange } from "@/lib/eva/v11/format";
import { buildGoalsView, normalizeGoalsSummary, type EvaGoalsSummary } from "@/lib/eva/v11/goals";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import { PartialDataNotice } from "@/components/eva/PartialDataNotice";
import { describeError } from "@/lib/eva/conversation-errors";
import { TelasJuntadas } from "@/components/eva/TelasJuntadas";

const NO_DATA = "—";

function count(value: number | null | undefined) {
  return value === null || value === undefined ? NO_DATA : String(value);
}

function MetricOrSkeleton<T>({
  block,
  label,
  value,
  helper,
  icon,
  tone,
}: {
  block: OverviewBlock<T>;
  label: string;
  value: string;
  helper: string;
  icon: LucideIcon;
  tone?: "neutral" | "info" | "success" | "warning" | "danger";
}) {
  if (block.enabled && block.isLoading) {
    return (
      <GlassCard className="p-5">
        <Skeleton className="size-11 rounded-2xl" />
        <Skeleton className="mt-5 h-4 w-28" />
        <Skeleton className="mt-3 h-8 w-24" />
      </GlassCard>
    );
  }
  return (
    <MetricCard
      label={label}
      value={block.enabled ? value : NO_DATA}
      helper={block.enabled ? helper : "Sem acesso neste perfil"}
      icon={icon}
      tone={tone}
    />
  );
}

export function CompanyCLevelSpacePage() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const empresaId = context?.empresaId ?? null;
  const empresaName = useEmpresaRotulo();
  const destinations = getVisibleSpaceDestinations("company", context);
  const people = usePeopleBlock(context);
  const canRevendas = Boolean(empresaId) && hasEvaV11Capability(context, "org.manage");
  const revendas = useRevendaManagement(canRevendas ? empresaId : null);
  const revendaRows = revendas.data?.revendas ?? null;
  const activeRevendas = revendaRows?.filter((revenda) => revenda.active).length;
  const sellers = revendaRows?.reduce((total, revenda) => total + (revenda.sellerCount ?? 0), 0);

  return (
    <div className="space-y-6 pb-10">
      <PartialDataNotice failed={people.isError || revendas.isError} />
      <PageHeader
        eyebrow="EVA Flow"
        title={empresaName ?? "EVA"}
        description="Acompanhe a estrutura da empresa, a equipe e as revendas."
      />

      <section aria-label="Números da empresa" className="grid gap-4 md:grid-cols-2 xl:grid-cols-2">
        <MetricOrSkeleton
          block={people}
          label="Pessoas ativas"
          value={count(people.data?.activePeople)}
          helper="Com cargo ativo na equipe"
          icon={UsersRound}
          tone="info"
        />
        <MetricOrSkeleton
          block={{
            data: revendaRows,
            isLoading: revendas.isLoading,
            isError: revendas.isError,
            enabled: canRevendas,
          }}
          label="Revendas ativas"
          value={count(activeRevendas)}
          helper={
            revendaRows
              ? `${sellers ?? 0} ${sellers === 1 ? "vendedor" : "vendedores"} nas revendas`
              : "Sem dados"
          }
          icon={Store}
          tone="neutral"
        />
      </section>

      <SpaceDestinations title="Áreas da empresa" destinations={destinations} />
    </div>
  );
}

/** Demo-only screens stay out of production menus (see demo-screens.ts). */
const demoDestinations: readonly CLevelDestination[] = DEMO_SCREENS_ENABLED
  ? [
      {
        label: "Infraestrutura e LLM (demonstração)",
        href: "/sistema/infraestrutura",
        description: "Saúde e capacidade dos nós com dados de demonstração, sem coleta remota.",
      },
    ]
  : [];

export function EvaSystemCLevelSpacePage() {
  const runtime = useEvaV11Runtime();
  const context = runtime.data;
  const technology = useTechnologyBlock(context);
  const tech = technology.data;
  const destinations = [...getVisibleSpaceDestinations("eva_system", context), ...demoDestinations];
  const healthy =
    tech && tech.chips.BLOCKED === 0 && tech.devices.failing === 0 && tech.agents.active > 0;

  return (
    <div className="space-y-6 pb-10">
      <PartialDataNotice failed={technology.isError} />
      <PageHeader
        eyebrow="EVA Flow"
        title="Sistema EVA"
        description="Integrações, automação e as ferramentas que mantêm a EVA conectada."
        meta={
          tech
            ? [
                {
                  label: "Estado",
                  value: healthy ? "Operando" : "Com pontos de atenção",
                  tone: healthy ? "success" : "warning",
                },
              ]
            : undefined
        }
      />
      <TelasJuntadas parentHref="/sistema" />

      <section aria-label="Estado do sistema" className="grid gap-4 md:grid-cols-2 xl:grid-cols-4">
        <MetricOrSkeleton
          block={technology}
          label="Agentes ativos"
          value={tech ? `${tech.agents.active} de ${tech.agents.total}` : NO_DATA}
          helper="Agentes de atendimento ligados"
          icon={Bot}
          tone={tech?.agents.active ? "success" : "neutral"}
        />
        <MetricOrSkeleton
          block={technology}
          label="Chips conectados"
          value={tech ? String(tech.chips.ACTIVE) : NO_DATA}
          helper={
            tech ? `${tech.chips.WARMING} aquecendo · ${tech.chips.TOTAL} no total` : "Sem dados"
          }
          icon={Smartphone}
          tone="info"
        />
        <MetricOrSkeleton
          block={technology}
          label="Chips fora do ar"
          value={tech ? String(tech.chips.BLOCKED) : NO_DATA}
          helper="Desconectados, com erro ou pausados"
          icon={CheckCircle2}
          tone={tech?.chips.BLOCKED ? "danger" : "success"}
        />
        <MetricOrSkeleton
          block={technology}
          label="Dispositivos conectados"
          value={tech ? `${tech.devices.connected} de ${tech.devices.total}` : NO_DATA}
          helper={tech ? `${tech.devices.failing} com falha` : "Sem dados"}
          icon={Wifi}
          tone={tech?.devices.failing ? "warning" : "success"}
        />
      </section>

      <SpaceDestinations title="Áreas do sistema" destinations={destinations} />
    </div>
  );
}
