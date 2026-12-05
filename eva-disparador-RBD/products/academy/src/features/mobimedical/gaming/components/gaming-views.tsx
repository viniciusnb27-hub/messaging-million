import Link from "next/link";
import {
  ArrowLeft,
  ArrowRight,
  Award,
  Check,
  Clock3,
  Compass,
  Crosshair,
  History,
  Map,
  Medal,
  Settings2,
  ShieldCheck,
  Sparkles,
  Target,
  Trophy,
  Users,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import { GamingCityMapScene } from "@/features/mobimedical/gaming/components/gaming-city-map-scene";
import { kitchenMissionExternalId } from "@/features/mobimedical/gaming/mission-definition";
import type { GameMissionDefinition, GamingHubData, GamingMode } from "@/features/mobimedical/gaming/types";

export function ModeBadge({ mode }: { mode: GamingMode }) {
  const labels: Record<GamingMode, string> = {
    campaign: "Campanha",
    duty: "Plantão",
    arena: "Arena",
    laboratory: "Laboratório",
    league: "Liga",
  };
  return <Badge variant="outline" className="border-[#31C8CE]/30 bg-[#00A5BD]/10 text-[#A7F4F5]">{labels[mode]}</Badge>;
}

export function GamingHubView({ data }: { data: GamingHubData }) {
  const mission = data.missions[0];
  const modes = [
    { key: "duty" as const, href: "/app/gaming/plantao", title: "Plantão Comercial", description: "Cinco decisões curtas para praticar clareza e compliance.", icon: Target },
    { key: "arena" as const, href: "/app/gaming/arena", title: "Arena de Objeções", description: "Oito objeções reais com resposta consultiva e segura.", icon: Crosshair },
    { key: "laboratory" as const, href: "/app/gaming/laboratorio", title: "Laboratório", description: "Três casos para montar soluções B2C e B2B coerentes.", icon: Sparkles },
  ];

  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader
        eyebrow="Gaming MobiMedical"
        title="Operação Cuidado Real"
        description="Entre em operações simuladas, investigue necessidades e pratique vendas consultivas sem abrir mão do compliance."
        action={<Button asChild className="rounded-2xl"><Link href="/app/gaming/mapa"><Map className="size-4" />Abrir mapa</Link></Button>}
      />

      <section className="relative overflow-hidden rounded-[24px] border border-[#31C8CE]/30 bg-[#061C30] p-5 shadow-[0_24px_72px_rgba(0,0,0,0.26)] sm:p-8">
        <div className="absolute inset-0 opacity-70 [background:radial-gradient(circle_at_72%_18%,rgba(49,200,206,0.18),transparent_20rem),linear-gradient(135deg,transparent_50%,rgba(0,165,189,0.1))]" />
        <div className="relative grid gap-6 lg:grid-cols-[1fr_auto] lg:items-end">
          <div className="max-w-2xl">
            <div className="flex flex-wrap items-center gap-2">
              <ModeBadge mode="campaign" />
              <Badge variant="outline">{mission?.estimatedMinutes ?? 10} min</Badge>
              {mission?.completed ? <Badge className="border-[#22C55E]/30 bg-[#22C55E]/10 text-[#86EFAC]" variant="outline"><Check className="size-3" />Concluída</Badge> : null}
            </div>
            <h2 className="mt-5 text-2xl font-semibold text-white sm:text-3xl">{mission?.title ?? "A cozinha não pode parar"}</h2>
            <p className="mt-3 text-sm leading-7 text-[#B8C9D3]">Rede Sabor & Brasa. Marina pede preço antes de explicar a operação. Investigue turnos, impacto e decisores antes da proposta.</p>
            <div className="mt-5 flex flex-wrap gap-2 text-sm text-[#D8E8EE]">
              <span className="rounded-xl border border-white/10 bg-white/[0.04] px-3 py-2">7 pistas operacionais</span>
              <span className="rounded-xl border border-white/10 bg-white/[0.04] px-3 py-2">SPIN aplicado</span>
              <span className="rounded-xl border border-white/10 bg-white/[0.04] px-3 py-2">Compliance NR-1</span>
            </div>
          </div>
          <div className="grid gap-3 lg:w-56">
            <Button asChild className="h-12 rounded-2xl"><Link href={`/app/gaming/missoes/${mission?.externalId ?? kitchenMissionExternalId}/jogar`}>{data.recentSessions.some((item) => item.status === "in_progress") ? "Continuar missão" : "Entrar na missão"}<ArrowRight className="size-4" /></Link></Button>
            <Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming/competencias">Ver competências</Link></Button>
          </div>
        </div>
      </section>

      <section aria-label="Modos de prática" className="grid gap-4 md:grid-cols-3">
        {modes.map((mode) => {
          const Icon = mode.icon;
          const progress = data.practiceStats[mode.key];
          return (
            <Link key={mode.href} href={mode.href} className="group rounded-[20px] border border-white/10 bg-white/[0.035] p-5 transition hover:border-[#31C8CE]/40 hover:bg-[#00A5BD]/[0.07] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]">
              <div className="flex items-center justify-between gap-3"><Icon className="size-6 text-[#31C8CE]" /><span className="text-xs text-slate-400">{progress.completed}/{progress.total}</span></div>
              <h3 className="mt-5 font-semibold text-white">{mode.title}</h3>
              <p className="mt-2 text-sm leading-6 text-slate-400">{mode.description}</p>
              <Progress className="mt-4 h-1.5 bg-white/10" value={(progress.completed / progress.total) * 100} />
              <span className="mt-4 inline-flex items-center gap-1 text-sm font-medium text-[#A7F4F5]">Praticar <ArrowRight className="size-4 transition group-hover:translate-x-1" /></span>
            </Link>
          );
        })}
      </section>

      <section className="grid gap-4 lg:grid-cols-[1.1fr_0.9fr]">
        <GlassCard className="p-5 sm:p-6">
          <div className="flex items-start justify-between gap-3">
            <div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Carreira Gaming</p><h2 className="mt-2 text-xl font-semibold text-white">{data.profile.careerTitle}</h2></div>
            <Medal className="size-6 text-[#31C8CE]" />
          </div>
          <p className="mt-4 text-4xl font-semibold text-white">{data.totalXp} <span className="text-base font-medium text-slate-400">XP</span></p>
          <div className="mt-5 grid gap-3 sm:grid-cols-2">
            {Object.entries(data.competencyScores).length ? Object.entries(data.competencyScores).slice(0, 6).map(([competency, score]) => (
              <div key={competency} className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3">
                <div className="flex justify-between gap-2 text-sm"><span className="capitalize text-slate-300">{competency.replaceAll("_", " ")}</span><span className="text-[#A7F4F5]">{score}%</span></div>
                <Progress className="mt-2 h-2 bg-white/10" value={score} />
              </div>
            )) : <p className="text-sm leading-6 text-slate-400">Conclua a primeira missão para registrar suas competências.</p>}
          </div>
        </GlassCard>
        <div className="grid gap-4">
          <GlassCard className="p-5 sm:p-6">
            <div className="flex items-center gap-3"><ShieldCheck className="size-6 text-[#31C8CE]" /><div><h2 className="font-semibold text-white">Aprender sem risco comercial</h2><p className="mt-1 text-sm leading-6 text-slate-400">Promessas clínicas e de SST limitam a avaliação, mesmo quando a conversa parece persuasiva.</p></div></div>
            <Button asChild variant="outline" className="mt-5 rounded-2xl"><Link href="/app/training/compliance-limites">Revisar compliance</Link></Button>
          </GlassCard>
          <nav aria-label="Atalhos do Gaming" className="grid grid-cols-3 gap-2">
            <Button asChild variant="outline" className="h-auto min-h-16 rounded-2xl px-2 py-3"><Link href="/app/gaming/liga" className="flex-col gap-1"><Trophy className="size-4" /><span className="text-xs">Liga</span></Link></Button>
            <Button asChild variant="outline" className="h-auto min-h-16 rounded-2xl px-2 py-3"><Link href="/app/gaming/recompensas" className="flex-col gap-1"><Award className="size-4" /><span className="text-xs">Marcos</span></Link></Button>
            <Button asChild variant="outline" className="h-auto min-h-16 rounded-2xl px-2 py-3"><Link href="/app/gaming/configuracoes" className="flex-col gap-1"><Settings2 className="size-4" /><span className="text-xs">Ajustes</span></Link></Button>
          </nav>
        </div>
      </section>

      {data.recentSessions.length ? (
        <section>
          <div className="mb-4 flex items-center gap-2"><History className="size-5 text-[#31C8CE]" /><h2 className="text-lg font-semibold text-white">Histórico recente</h2></div>
          <div className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
            {data.recentSessions.map((gameSession) => (
              <Link key={gameSession.id} href={gameSession.status === "completed" ? `/app/gaming/missoes/${gameSession.missionExternalId}/resultado?session=${gameSession.id}` : `/app/gaming/missoes/${gameSession.missionExternalId}/jogar`} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-4 transition hover:border-[#31C8CE]/35">
                <div className="flex items-center justify-between gap-3"><Badge variant="outline">{gameSession.status === "completed" ? "Concluída" : "Em andamento"}</Badge>{typeof gameSession.scoreTotal === "number" ? <span className="font-semibold text-[#A7F4F5]">{gameSession.scoreTotal}</span> : null}</div>
                <p className="mt-3 font-medium text-white">{gameSession.missionTitle}</p>
                <p className="mt-1 inline-flex items-center gap-1 text-xs text-slate-500"><Clock3 className="size-3" />{new Date(gameSession.lastActivityAt).toLocaleDateString("pt-BR")}</p>
              </Link>
            ))}
          </div>
        </section>
      ) : null}
    </div>
  );
}

export function GamingMapView({ data }: { data: GamingHubData }) {
  return <div className="py-3 sm:py-5"><GamingCityMapScene data={data} /></div>;
}

export function MissionBriefingView({ mission }: { mission: GameMissionDefinition }) {
  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow={`Campanha - ${mission.district}`} title={mission.title} description="Sua vitória não é fechar um contrato: é conduzir um diagnóstico seguro e conquistar a próxima conversa certa." />
      <section className="grid gap-5 lg:grid-cols-[0.9fr_1.1fr]">
        <GlassCard className="p-6">
          <p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Briefing</p>
          <h2 className="mt-3 text-2xl font-semibold text-white">{mission.contact.company}</h2>
          <p className="mt-2 text-sm text-slate-400">{mission.contact.name}, {mission.contact.role}</p>
          <p className="mt-6 rounded-[16px] border border-white/10 bg-white/[0.035] p-4 text-sm leading-6 text-slate-200">“{mission.openingMessage}”</p>
          <div className="mt-6 grid gap-3 text-sm text-slate-300">
            {mission.objectives.map((objective) => <p key={objective}><Check className="mr-2 inline size-4 text-[#31C8CE]" />{objective}</p>)}
          </div>
        </GlassCard>
        <div className="grid gap-5">
          <GlassCard className="p-6">
            <div className="flex items-center gap-3"><Compass className="size-5 text-[#31C8CE]" /><h2 className="text-xl font-semibold text-white">Escolha seu nível de apoio</h2></div>
            <div className="mt-5 grid gap-3 sm:grid-cols-2">
              <Link href={`/app/gaming/missoes/${mission.externalId}/jogar?difficulty=guided`} className="rounded-[18px] border border-[#31C8CE]/35 bg-[#00A5BD]/10 p-4 transition hover:bg-[#00A5BD]/[0.16] focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]"><p className="font-semibold text-white">Modo Guiado</p><p className="mt-2 text-sm leading-6 text-slate-300">Pistas próximas, etapas SPIN visíveis e alternativas de resposta.</p><span className="mt-4 inline-flex items-center gap-1 text-sm text-[#A7F4F5]">Começar <ArrowRight className="size-4" /></span></Link>
              <Link href={`/app/gaming/missoes/${mission.externalId}/jogar?difficulty=consultant`} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-4 transition hover:border-[#31C8CE]/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]"><p className="font-semibold text-white">Modo Consultor</p><p className="mt-2 text-sm leading-6 text-slate-300">Menos indicações, fatos ocultos e leitura mais autônoma da operação.</p><span className="mt-4 inline-flex items-center gap-1 text-sm text-[#A7F4F5]">Começar <ArrowRight className="size-4" /></span></Link>
            </div>
          </GlassCard>
        </div>
      </section>
    </div>
  );
}

export function GamingCompetenciesView({ data }: { data: GamingHubData }) {
  const skills = [
    ["produto", "Produto MobiMedical"],
    ["icp_personas", "ICP e personas"],
    ["spin", "SPIN Selling"],
    ["comunicacao", "Comunicação"],
    ["objecoes", "Objeções"],
    ["compliance", "Compliance e NR-1"],
    ["qualificacao", "Qualificação e decisores"],
    ["fechamento", "Fechamento e próximo passo"],
    ["implantacao", "Implantação e adesão"],
  ] as const;
  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow="Mapa individual" title="Competências MobiMedical" description="Acompanhe domínio real por prática. Sua nota individual permanece privada." action={<Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming"><ArrowLeft className="size-4" />Voltar ao hub</Link></Button>} />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {skills.map(([key, label]) => {
          const score = data.competencyScores[key] ?? 0;
          return <GlassCard key={key} className="p-5"><div className="flex items-center justify-between"><Users className="size-5 text-[#31C8CE]" /><span className="text-2xl font-semibold text-white">{score}%</span></div><h2 className="mt-5 font-semibold text-white">{label}</h2><Progress className="mt-3 h-2 bg-white/10" value={score} /><p className="mt-3 text-sm leading-6 text-slate-400">{score ? "Calculada a partir das suas missões e práticas." : "Conclua uma prática relacionada para registrar esta competência."}</p></GlassCard>;
        })}
      </section>
    </div>
  );
}
