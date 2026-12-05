"use client";

import Link from "next/link";
import { useState } from "react";
import { ArrowLeft, ShieldCheck, Trophy, Users } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import type { GamingHubData } from "@/features/mobimedical/gaming/types";

export function GamingLeagueView({ data }: { data: GamingHubData }) {
  const [optedIn, setOptedIn] = useState(data.profile.leaderboardOptIn);
  const [pending, setPending] = useState(false);
  const [status, setStatus] = useState("");
  const collectiveXp = data.leaderboard.reduce((total, entry) => total + entry.totalXp, 0);

  async function toggleParticipation() {
    setPending(true);
    setStatus("");
    const nextValue = !optedIn;
    try {
      const response = await fetch("/api/gaming/preferences", {
        method: "PATCH",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ leaderboardOptIn: nextValue }),
      });
      if (!response.ok) throw new Error();
      setOptedIn(nextValue);
      setStatus(nextValue ? "Participação ativada. Seu nome aparecerá na próxima atualização." : "Participação desativada. Sua evolução continua privada.");
    } catch {
      setStatus("Não foi possível atualizar sua participação.");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow="Competição cooperativa" title="Liga Mobi" description="A Liga valoriza evolução e boas práticas. Participar do ranking é opcional e notas baixas nunca são expostas." action={<Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming"><ArrowLeft className="size-4" />Voltar ao hub</Link></Button>} />
      <section className="grid gap-5 lg:grid-cols-[0.78fr_1.22fr]">
        <GlassCard className="p-6">
          <div className="flex items-center justify-between gap-3"><Trophy className="size-7 text-[#31C8CE]" /><Badge variant="outline">Temporada Cuidado Real</Badge></div>
          <p className="mt-6 text-4xl font-semibold text-white">{collectiveXp}</p>
          <p className="mt-1 text-sm text-slate-400">XP coletivo dos participantes</p>
          <div className="mt-6 rounded-2xl border border-white/10 bg-white/[0.035] p-4"><p className="font-medium text-white">Sua privacidade</p><p className="mt-2 text-sm leading-6 text-slate-400">Seu score de missão permanece privado. A Liga usa apenas XP acumulado por práticas responsáveis.</p></div>
          <Button type="button" variant={optedIn ? "outline" : "default"} disabled={pending} className="mt-5 w-full rounded-2xl" onClick={() => void toggleParticipation()}>{optedIn ? "Sair do ranking" : "Participar do ranking"}</Button>
          {status ? <p role="status" className="mt-3 text-sm leading-6 text-slate-400">{status}</p> : null}
        </GlassCard>
        <GlassCard className="p-6">
          <div className="flex items-center gap-3"><Users className="size-6 text-[#31C8CE]" /><div><h2 className="text-xl font-semibold text-white">Evolução da equipe</h2><p className="mt-1 text-sm text-slate-400">Somente pessoas que escolheram participar.</p></div></div>
          <div className="mt-5 grid gap-3">{data.leaderboard.length ? data.leaderboard.map((entry) => <div key={`${entry.position}-${entry.name}`} className="grid grid-cols-[auto_1fr_auto] items-center gap-3 rounded-[16px] border border-white/10 bg-white/[0.035] p-3"><span className="grid size-9 place-items-center rounded-full border border-[#31C8CE]/25 bg-[#00A5BD]/10 font-semibold text-[#A7F4F5]">{entry.position}</span><div><p className="font-medium text-white">{entry.name}</p><p className="text-xs text-slate-500">{entry.careerTitle}</p></div><span className="text-sm font-semibold text-[#A7F4F5]">{entry.totalXp} XP</span></div>) : <div className="rounded-2xl border border-dashed border-white/10 p-6 text-center"><ShieldCheck className="mx-auto size-6 text-[#31C8CE]" /><p className="mt-3 text-sm text-slate-400">A temporada começa quando os primeiros vendedores aceitarem participar.</p></div>}</div>
        </GlassCard>
      </section>
    </div>
  );
}
