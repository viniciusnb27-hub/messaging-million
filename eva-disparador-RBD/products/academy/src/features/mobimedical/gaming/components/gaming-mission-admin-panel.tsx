"use client";

import { useMemo, useState } from "react";
import { useRouter } from "next/navigation";
import { Archive, Braces, CheckCircle2, Copy, Eye, Save, Upload } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard, PageHeader } from "@/components/yatta/primitives";
import type { GameAnalyticsSummary, GameMissionAdminVersion } from "@/features/mobimedical/gaming/gaming-admin-repository";
import { cn } from "@/lib/utils";

type GamingMissionAdminPanelProps = {
  versions: GameMissionAdminVersion[];
  canPublish: boolean;
  analytics: GameAnalyticsSummary;
};

export function GamingMissionAdminPanel({ versions, canPublish, analytics }: GamingMissionAdminPanelProps) {
  const router = useRouter();
  const [selectedId, setSelectedId] = useState(versions[0]?.id ?? "");
  const selected = versions.find((version) => version.id === selectedId) ?? versions[0];
  const [draftTextById, setDraftTextById] = useState<Record<string, string>>({});
  const [pending, setPending] = useState(false);
  const [status, setStatus] = useState("");
  const definitionText = selected ? draftTextById[selected.id] ?? JSON.stringify(selected.definition, null, 2) : "";
  const parsedPreview = useMemo(() => {
    try {
      return JSON.parse(definitionText) as Record<string, unknown>;
    } catch {
      return null;
    }
  }, [definitionText]);

  async function request(path: string, init: RequestInit) {
    setPending(true);
    setStatus("");
    try {
      const response = await fetch(path, { ...init, headers: { "content-type": "application/json", ...(init.headers ?? {}) } });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) throw new Error(typeof payload.error === "string" ? payload.error : "Ação não concluída.");
      setStatus("Ação concluída e registrada na auditoria.");
      router.refresh();
    } catch (error) {
      setStatus(error instanceof Error ? error.message : "Não foi possível concluir a ação.");
    } finally {
      setPending(false);
    }
  }

  async function saveDraft() {
    if (!selected || !parsedPreview) {
      setStatus("Corrija o JSON antes de salvar.");
      return;
    }
    await request(`/api/admin/gaming/missions/${selected.id}`, { method: "PATCH", body: JSON.stringify({ definition: parsedPreview }) });
  }

  return (
    <section className="grid gap-6">
      <PageHeader eyebrow="Gaming MobiMedical" title="Catálogo versionado de missões" description="Versões publicadas são imutáveis. Edite um rascunho validado, confira o resumo e publique com auditoria." />
      <div className="grid grid-cols-2 gap-3 lg:grid-cols-6">
        {[
          ["Em andamento", analytics.activeSessions],
          ["Concluídas", analytics.completedSessions],
          ["Score médio", analytics.averageScore],
          ["Práticas", analytics.practiceAttempts],
          ["Riscos críticos", analytics.criticalComplianceEvents],
          ["Fallback 2D", analytics.fallbackActivations],
        ].map(([label, value]) => <div key={String(label)} className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3"><p className="text-xs text-slate-500">{label}</p><p className="mt-1 text-2xl font-semibold text-white">{value}</p></div>)}
      </div>
      {!versions.length ? <GlassCard className="p-6"><p className="text-sm text-slate-400">Nenhuma missão Gaming cadastrada.</p></GlassCard> : (
        <div className="grid gap-5 xl:grid-cols-[0.68fr_1.32fr]">
          <GlassCard className="p-5">
            <div className="flex items-center justify-between gap-3"><h2 className="font-semibold text-white">Versões</h2>{canPublish && selected ? <Button size="sm" variant="outline" disabled={pending} className="rounded-xl" onClick={() => void request("/api/admin/gaming/missions", { method: "POST", body: JSON.stringify({ sourceMissionId: selected.id }) })}><Copy className="size-4" />Duplicar</Button> : null}</div>
            <div className="mt-4 grid gap-2">{versions.map((version) => <button key={version.id} type="button" onClick={() => setSelectedId(version.id)} className={cn("rounded-[16px] border p-3 text-left transition focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-[#31C8CE]", selected?.id === version.id ? "border-[#31C8CE]/40 bg-[#00A5BD]/10" : "border-white/10 bg-white/[0.035]")}><div className="flex items-center justify-between gap-2"><span className="font-medium text-white">v{version.version} · {version.title}</span><Badge variant={version.status === "published" ? "default" : "outline"}>{version.status === "published" ? "Publicada" : version.status === "draft" ? "Rascunho" : "Arquivada"}</Badge></div><p className="mt-1 text-xs text-slate-500">{version.externalId} · {version.district}</p></button>)}</div>
          </GlassCard>

          {selected ? <div className="grid gap-5">
            <GlassCard className="p-5">
              <div className="flex flex-wrap items-center justify-between gap-3"><div className="flex items-center gap-2"><Braces className="size-5 text-[#31C8CE]" /><div><h2 className="font-semibold text-white">Definição JSON</h2><p className="text-xs text-slate-500">Schema validado no servidor antes de salvar e publicar.</p></div></div><div className="flex flex-wrap gap-2">{canPublish && selected.status === "draft" ? <><Button size="sm" variant="outline" disabled={pending || !parsedPreview} className="rounded-xl" onClick={() => void saveDraft()}><Save className="size-4" />Salvar</Button><Button size="sm" disabled={pending || !parsedPreview} className="rounded-xl" onClick={() => void request(`/api/admin/gaming/missions/${selected.id}/publish`, { method: "POST", body: "{}" })}><Upload className="size-4" />Publicar</Button><Button size="sm" variant="destructive" disabled={pending} className="rounded-xl" onClick={() => void request(`/api/admin/gaming/missions/${selected.id}/archive`, { method: "POST", body: "{}" })}><Archive className="size-4" />Arquivar</Button></> : null}</div></div>
              <Textarea aria-label="Definição JSON da missão" readOnly={!canPublish || selected.status !== "draft"} spellCheck={false} value={definitionText} onChange={(event) => setDraftTextById((current) => ({ ...current, [selected.id]: event.target.value }))} className="mt-5 min-h-[32rem] resize-y rounded-2xl border-white/10 bg-[#020B14] font-mono text-xs leading-5" />
              <div className="mt-3 flex items-center gap-2 text-sm">{parsedPreview ? <><CheckCircle2 className="size-4 text-[#22C55E]" /><span className="text-[#BBF7D0]">JSON válido para envio ao servidor.</span></> : <span className="text-[#FCA5A5]">JSON inválido. A publicação permanece bloqueada.</span>}</div>
              {status ? <p role="status" className="mt-3 rounded-xl border border-white/10 bg-white/[0.035] p-3 text-sm text-slate-300">{status}</p> : null}
            </GlassCard>
            <GlassCard className="p-5">
              <div className="flex items-center gap-2"><Eye className="size-5 text-[#31C8CE]" /><h2 className="font-semibold text-white">Pré-visualização técnica</h2></div>
              {parsedPreview ? <div className="mt-4 grid gap-3 sm:grid-cols-3"><div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3"><p className="text-xs text-slate-500">Título</p><p className="mt-1 font-medium text-white">{String(parsedPreview.title ?? "-")}</p></div><div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3"><p className="text-xs text-slate-500">Pistas</p><p className="mt-1 font-medium text-white">{Array.isArray(parsedPreview.clues) ? parsedPreview.clues.length : 0}</p></div><div className="rounded-[16px] border border-white/10 bg-white/[0.035] p-3"><p className="text-xs text-slate-500">Ações de diálogo</p><p className="mt-1 font-medium text-white">{Array.isArray(parsedPreview.dialogueActions) ? parsedPreview.dialogueActions.length : 0}</p></div></div> : <p className="mt-4 text-sm text-slate-400">A prévia volta quando o JSON estiver válido.</p>}
              <p className="mt-4 text-xs leading-5 text-slate-500">A prévia administrativa nunca concede XP nem altera progresso de vendedores.</p>
            </GlassCard>
          </div> : null}
        </div>
      )}
    </section>
  );
}
