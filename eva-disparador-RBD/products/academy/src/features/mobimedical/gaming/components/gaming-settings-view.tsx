"use client";

import Link from "next/link";
import { useState } from "react";
import { Accessibility, ArrowLeft, Gauge, MonitorSmartphone, Save } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import { useEssentialModePreference } from "@/features/mobimedical/gaming/essential-mode-preference";
import type { GameProfileSummary } from "@/features/mobimedical/gaming/types";
import { cn } from "@/lib/utils";

export function GamingSettingsView({ profile }: { profile: GameProfileSummary }) {
  const { essentialMode, setEssentialMode } = useEssentialModePreference();
  const [preferredMode, setPreferredMode] = useState(profile.preferredMode);
  const [qualityPreference, setQualityPreference] = useState(profile.qualityPreference);
  const [pending, setPending] = useState(false);
  const [status, setStatus] = useState("");

  async function save() {
    setPending(true);
    setStatus("");
    try {
      const response = await fetch("/api/gaming/preferences", {
        method: "PATCH",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ preferredMode, qualityPreference }),
      });
      if (!response.ok) throw new Error();
      setEssentialMode(preferredMode === "essential");
      setStatus("Preferências salvas para as próximas missões.");
    } catch {
      setStatus("Não foi possível salvar as preferências.");
    } finally {
      setPending(false);
    }
  }

  return (
    <div className="grid gap-6 py-5 sm:py-6">
      <PageHeader eyebrow="Configurações do jogo" title="Controle sua experiência" description="Ajuste apoio, desempenho e acessibilidade sem alterar a avaliação das competências." action={<Button asChild variant="outline" className="rounded-2xl"><Link href="/app/gaming"><ArrowLeft className="size-4" />Voltar ao hub</Link></Button>} />
      <section className="grid gap-5 lg:grid-cols-2">
        <GlassCard className="p-6">
          <div className="flex items-center gap-3"><Accessibility className="size-6 text-[#31C8CE]" /><div><h2 className="text-xl font-semibold text-white">Formato preferido</h2><p className="mt-1 text-sm text-slate-400">Você pode trocar durante a missão.</p></div></div>
          <div className="mt-5 grid gap-2 sm:grid-cols-3">
            {([
              ["guided", "Guiado", "Etapas e pistas visíveis"],
              ["consultant", "Consultor", "Menos indicações"],
              ["essential", "Essencial", "Experiência 2D acessível"],
            ] as const).map(([value, label, description]) => <button key={value} type="button" aria-pressed={preferredMode === value} onClick={() => setPreferredMode(value)} className={cn("min-h-24 rounded-2xl border p-3 text-left transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]", preferredMode === value ? "border-[#31C8CE]/45 bg-[#00A5BD]/12" : "border-white/10 bg-white/[0.035]")}><span className="font-medium text-white">{label}</span><span className="mt-1 block text-xs leading-5 text-slate-400">{description}</span></button>)}
          </div>
          <p className="mt-4 text-sm leading-6 text-slate-400">Modo Essencial local: {essentialMode ? "ativo" : "inativo"}.</p>
        </GlassCard>
        <GlassCard className="p-6">
          <div className="flex items-center gap-3"><Gauge className="size-6 text-[#31C8CE]" /><div><h2 className="text-xl font-semibold text-white">Qualidade do cenário</h2><p className="mt-1 text-sm text-slate-400">Ajuste o uso de bateria e GPU.</p></div></div>
          <div className="mt-5 grid grid-cols-2 gap-2">
            {([
              ["auto", "Automática"],
              ["high", "Alta"],
              ["balanced", "Equilibrada"],
              ["economy", "Economia"],
            ] as const).map(([value, label]) => <button key={value} type="button" aria-pressed={qualityPreference === value} onClick={() => setQualityPreference(value)} className={cn("min-h-12 rounded-2xl border px-3 py-2 text-sm transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]", qualityPreference === value ? "border-[#31C8CE]/45 bg-[#00A5BD]/12 text-white" : "border-white/10 bg-white/[0.035] text-slate-400")}>{label}</button>)}
          </div>
          <p className="mt-4 text-sm leading-6 text-slate-400"><MonitorSmartphone className="mr-2 inline size-4 text-[#31C8CE]" />Movimento reduzido do sistema é respeitado automaticamente.</p>
        </GlassCard>
      </section>
      <div className="flex flex-col items-stretch gap-3 sm:flex-row sm:items-center sm:justify-end">{status ? <p role="status" className="text-sm text-slate-400">{status}</p> : null}<Button type="button" disabled={pending} onClick={() => void save()} className="rounded-2xl"><Save className="size-4" />Salvar preferências</Button></div>
    </div>
  );
}
