import Link from "next/link";
import { AlertTriangle, ArrowLeft, BadgeCheck, BookOpen, Map, RotateCcw, ShieldCheck, Sparkles } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import { getMissionEvaluation } from "@/features/mobimedical/gaming/mission-engine";
import type { GameSession, ScoreBreakdown } from "@/features/mobimedical/gaming/types";

const scoreLabels: Array<[keyof Omit<ScoreBreakdown, "total" | "cappedByCompliance">, string, number]> = [
  ["diagnosisAndSpin", "Diagnóstico e SPIN", 30],
  ["solutionFit", "Adequação da solução", 20],
  ["communication", "Comunicação", 15],
  ["objections", "Tratamento de objeções", 15],
  ["compliance", "Compliance", 10],
  ["nextStep", "Próximo passo", 10],
];

export function MissionResultView({ gameSession }: { gameSession: GameSession }) {
  const evaluation = getMissionEvaluation(gameSession.state, gameSession.missionDefinition);
  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader
        eyebrow="Debriefing da missão"
        title="O que sua condução gerou"
        description="O objetivo era construir clareza, não vencer uma discussão. Veja o que preservar e o que praticar na próxima tentativa."
        action={<Button asChild variant="outline" className="rounded-2xl"><Link href={`/app/gaming/missoes/${gameSession.missionExternalId}/jogar?difficulty=${gameSession.difficulty}`}><RotateCcw className="size-4" />Jogar novamente</Link></Button>}
      />

      <section className="grid gap-5 lg:grid-cols-[0.72fr_1.28fr]">
        <GlassCard className="p-6">
          <div className="flex items-center justify-between gap-3"><Badge variant={evaluation.successful ? "default" : "outline"}>{evaluation.successful ? "Missão bem conduzida" : "Prática concluída"}</Badge><span className="text-sm text-slate-400">+{gameSession.xpEarned ?? 0} XP</span></div>
          <p className="mt-4 text-6xl font-semibold text-white">{evaluation.scoreTotal}</p>
          <p className="mt-1 text-sm text-slate-400">de 100 pontos</p>
          {evaluation.scoreBreakdown.cappedByCompliance ? <p className="mt-4 rounded-2xl border border-[#EF4444]/25 bg-[#EF4444]/10 p-3 text-sm leading-6 text-[#FCA5A5]"><AlertTriangle className="mr-2 inline size-4" />Uma promessa crítica limitou a nota máxima a 60.</p> : null}
          <div className="mt-6 grid gap-4">
            {scoreLabels.map(([key, label, maximum]) => {
              const score = evaluation.scoreBreakdown[key];
              return <div key={key}><div className="flex justify-between gap-3 text-sm"><span className="text-slate-300">{label}</span><span className="text-[#A7F4F5]">{score}/{maximum}</span></div><Progress className="mt-2 h-2 bg-white/10" value={(score / maximum) * 100} /></div>;
            })}
          </div>
        </GlassCard>

        <div className="grid gap-5">
          <GlassCard className="p-6">
            <h2 className="text-xl font-semibold text-white">Pontos fortes</h2>
            <div className="mt-4 grid gap-2">{evaluation.strengths.length ? evaluation.strengths.map((item) => <p key={item} className="rounded-[16px] border border-[#22C55E]/20 bg-[#22C55E]/[0.07] p-3 text-sm leading-6 text-[#BBF7D0]"><BadgeCheck className="mr-2 inline size-4" />{item}</p>) : <p className="text-sm text-slate-400">A próxima tentativa pode construir os primeiros destaques.</p>}</div>
          </GlassCard>
          <GlassCard className="p-6">
            <h2 className="text-xl font-semibold text-white">Oportunidades de melhoria</h2>
            <div className="mt-4 grid gap-2">{evaluation.improvements.map((item) => <p key={item} className="rounded-[16px] border border-[#F59E0B]/20 bg-[#F59E0B]/[0.07] p-3 text-sm leading-6 text-[#FDE68A]">{item}</p>)}</div>
          </GlassCard>
        </div>
      </section>

      <section className="grid gap-5 lg:grid-cols-3">
        <GlassCard className="p-5">
          <div className="flex items-center gap-2"><Sparkles className="size-5 text-[#31C8CE]" /><h2 className="font-semibold text-white">Informações descobertas</h2></div>
          <div className="mt-4 grid gap-2">{evaluation.discoveredFacts.length ? evaluation.discoveredFacts.map((fact) => <p key={fact} className="text-sm leading-6 text-slate-300">• {fact}</p>) : <p className="text-sm text-slate-400">Nenhuma informação operacional foi aprofundada.</p>}</div>
        </GlassCard>
        <GlassCard className="p-5">
          <div className="flex items-center gap-2"><ShieldCheck className="size-5 text-[#31C8CE]" /><h2 className="font-semibold text-white">Momentos críticos</h2></div>
          <div className="mt-4 grid gap-2">{evaluation.criticalMoments.length ? evaluation.criticalMoments.map((moment) => <p key={moment} className="text-sm leading-6 text-slate-300">• {moment}</p>) : <p className="text-sm text-[#BBF7D0]">Nenhum momento crítico de risco foi registrado.</p>}</div>
        </GlassCard>
        <GlassCard className="p-5">
          <div className="flex items-center gap-2"><BookOpen className="size-5 text-[#31C8CE]" /><h2 className="font-semibold text-white">Próxima prática</h2></div>
          <div className="mt-4 grid gap-3">{evaluation.recommendations.length ? evaluation.recommendations.map((recommendation) => <Link key={recommendation.moduleSlug} href={`/app/training/${recommendation.moduleSlug}`} className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3 transition hover:border-[#31C8CE]/35"><p className="font-medium text-white">{recommendation.title}</p><p className="mt-1 text-sm leading-5 text-slate-400">{recommendation.reason}</p></Link>) : <p className="text-sm leading-6 text-[#BBF7D0]">Condução consistente. Refaça em Modo Consultor para consolidar a prática.</p>}</div>
        </GlassCard>
      </section>

      <div className="flex flex-col gap-3 sm:flex-row sm:justify-end">
        <Button asChild variant="outline" className="rounded-2xl"><Link href="/app/dashboard"><ArrowLeft className="size-4" />Voltar à Academy</Link></Button>
        <Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming/mapa"><Map className="size-4" />Voltar ao mapa</Link></Button>
        <Button asChild className="rounded-2xl"><Link href={`/app/gaming/missoes/${gameSession.missionExternalId}/jogar?difficulty=${gameSession.difficulty}`}><RotateCcw className="size-4" />Refazer missão</Link></Button>
      </div>
    </div>
  );
}
