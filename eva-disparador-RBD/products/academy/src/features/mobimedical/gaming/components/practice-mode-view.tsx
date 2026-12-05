"use client";

import Link from "next/link";
import { useState } from "react";
import { ArrowLeft, ArrowRight, Check, RotateCcw, X } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import { ModeBadge } from "@/features/mobimedical/gaming/components/gaming-views";
import { getPracticeChallenges } from "@/features/mobimedical/gaming/practice-content";
import type { GamePracticeMode, GamePracticeResult } from "@/features/mobimedical/gaming/types";
import { cn } from "@/lib/utils";

type GamingPracticeViewProps = {
  mode: GamePracticeMode;
  initialCompleted: number;
};

const modeCopy: Record<GamePracticeMode, { title: string; description: string }> = {
  duty: { title: "Plantão Comercial", description: "Cinco desafios de dois a cinco minutos para começar o dia com decisões mais seguras." },
  arena: { title: "Arena de Objeções", description: "Oito objeções comuns, tratadas sem pressão, improviso ou promessa indevida." },
  laboratory: { title: "Laboratório de Soluções", description: "Três casos para conectar persona, dor, impacto, solução, limite e próximo passo." },
};

export function GamingPracticeView({ mode, initialCompleted }: GamingPracticeViewProps) {
  const challenges = getPracticeChallenges(mode);
  const [index, setIndex] = useState(0);
  const [result, setResult] = useState<GamePracticeResult | null>(null);
  const [selectedChoiceId, setSelectedChoiceId] = useState<string | null>(null);
  const [completedThisSession, setCompletedThisSession] = useState(new Set<string>());
  const [pending, setPending] = useState(false);
  const [error, setError] = useState("");
  const challenge = challenges[index];
  const completedCount = Math.min(challenges.length, initialCompleted + completedThisSession.size);
  const finishedRound = index === challenges.length - 1 && Boolean(result);

  async function answer(choiceId: string) {
    if (pending || result) return;
    setPending(true);
    setError("");
    setSelectedChoiceId(choiceId);
    try {
      const response = await fetch("/api/gaming/practice", {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ challengeId: challenge.id, choiceId }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) {
        setError(typeof payload.error === "string" ? payload.error : "Não foi possível registrar sua resposta.");
        setSelectedChoiceId(null);
        return;
      }
      const practiceResult = payload.result as GamePracticeResult;
      setResult(practiceResult);
      if (practiceResult.correct) setCompletedThisSession((current) => new Set(current).add(challenge.id));
    } catch {
      setError("A conexão falhou. Tente responder novamente.");
      setSelectedChoiceId(null);
    } finally {
      setPending(false);
    }
  }

  function advance() {
    if (index < challenges.length - 1) setIndex((current) => current + 1);
    else setIndex(0);
    setResult(null);
    setSelectedChoiceId(null);
    setError("");
  }

  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow="Gaming MobiMedical" title={modeCopy[mode].title} description={modeCopy[mode].description} action={<Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming"><ArrowLeft className="size-4" />Voltar ao hub</Link></Button>} />
      <div className="mx-auto w-full max-w-3xl">
        <div className="mb-4 flex items-center justify-between gap-3"><ModeBadge mode={mode} /><span className="text-sm text-slate-400">{completedCount}/{challenges.length} concluídos</span></div>
        <Progress className="mb-5 h-2 bg-white/10" value={(completedCount / challenges.length) * 100} />
        <GlassCard className="p-5 sm:p-8">
          <div className="flex flex-wrap items-center gap-2"><Badge variant="outline">Caso {index + 1} de {challenges.length}</Badge><Badge variant="outline" className="capitalize">{challenge.competency.replaceAll("_", " ")}</Badge></div>
          <p className="mt-5 text-sm leading-6 text-[#A7F4F5]">{challenge.context}</p>
          <h2 className="mt-3 text-xl font-semibold leading-8 text-white sm:text-2xl">{challenge.prompt}</h2>
          <div className="mt-6 grid gap-3">
            {challenge.choices.map((choice) => {
              const selected = selectedChoiceId === choice.id;
              return (
                <button key={choice.id} type="button" disabled={pending || Boolean(result)} onClick={() => void answer(choice.id)} className={cn("min-h-14 rounded-2xl border p-4 text-left text-sm leading-6 transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE] disabled:cursor-default", result && choice.correct ? "border-[#22C55E]/40 bg-[#22C55E]/10 text-[#BBF7D0]" : result && selected && !choice.correct ? "border-[#EF4444]/40 bg-[#EF4444]/10 text-[#FCA5A5]" : "border-white/10 bg-white/[0.035] text-slate-200 hover:border-[#31C8CE]/35 hover:bg-[#00A5BD]/10")}>
                  <span className="flex items-start gap-3">{result && choice.correct ? <Check className="mt-1 size-4 shrink-0" /> : result && selected ? <X className="mt-1 size-4 shrink-0" /> : <span className="mt-1 size-4 shrink-0 rounded-full border border-[#31C8CE]/40" />}<span>{choice.label}</span></span>
                </button>
              );
            })}
          </div>
          {error ? <p role="alert" className="mt-5 rounded-2xl border border-[#EF4444]/25 bg-[#EF4444]/10 p-4 text-sm text-[#FCA5A5]">{error}</p> : null}
          {result ? (
            <div role="status" className={cn("mt-5 rounded-2xl border p-4", result.correct ? "border-[#22C55E]/25 bg-[#22C55E]/10" : "border-[#F59E0B]/25 bg-[#F59E0B]/10")}>
              <p className={cn("font-semibold", result.correct ? "text-[#BBF7D0]" : "text-[#FDE68A]")}>{result.correct ? "Boa decisão" : "Vale revisar"} {result.xpEarned ? `· +${result.xpEarned} XP` : ""}</p>
              <p className="mt-2 text-sm leading-6 text-slate-200">{result.feedback}</p>
              <p className="mt-2 text-sm leading-6 text-slate-400">{result.explanation}</p>
            </div>
          ) : null}
          {result ? <Button className="mt-5 w-full rounded-2xl" onClick={advance}>{finishedRound ? <RotateCcw className="size-4" /> : <ArrowRight className="size-4" />}{finishedRound ? "Recomeçar rodada" : "Próximo desafio"}</Button> : null}
        </GlassCard>
      </div>
    </div>
  );
}
