import Link from "next/link";
import { ArrowLeft, Award, Check, Lock } from "lucide-react";
import { Button } from "@/components/ui/button";
import { PageHeader } from "@/components/yatta/primitives";
import { gameAchievementCatalog } from "@/features/mobimedical/gaming/progression-content";
import type { GameAchievement } from "@/features/mobimedical/gaming/types";

export function GamingRewardsView({ achievements }: { achievements: GameAchievement[] }) {
  const earnedIds = new Set(achievements.map((achievement) => achievement.id));
  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow="Recompensas profissionais" title="Marcos da sua jornada" description="Cada marco reconhece uma competência comercial aplicável. Não existem moedas, sorteios ou bloqueio de estudo." action={<Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming"><ArrowLeft className="size-4" />Voltar ao hub</Link></Button>} />
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {gameAchievementCatalog.map((achievement) => {
          const earned = earnedIds.has(achievement.id);
          return <article key={achievement.id} className="rounded-[18px] border border-white/10 bg-white/[0.035] p-5"><div className={earned ? "grid size-12 place-items-center rounded-2xl border border-[#22C55E]/25 bg-[#22C55E]/10 text-[#86EFAC]" : "grid size-12 place-items-center rounded-2xl border border-white/10 bg-white/[0.035] text-slate-500"}>{earned ? <Check className="size-5" /> : <Lock className="size-5" />}</div><h2 className="mt-5 font-semibold text-white">{achievement.title}</h2><p className="mt-2 text-sm leading-6 text-slate-400">{achievement.description}</p><p className={earned ? "mt-5 inline-flex items-center gap-2 text-sm text-[#86EFAC]" : "mt-5 inline-flex items-center gap-2 text-sm text-slate-500"}><Award className="size-4" />{earned ? "Conquistado" : "Em evolução"}</p></article>;
        })}
      </section>
    </div>
  );
}
