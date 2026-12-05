"use client";

import Link from "next/link";
import { useCallback, useEffect, useMemo, useState } from "react";
import { useReducedMotion } from "framer-motion";
import {
  ArrowLeft,
  BadgeCheck,
  Check,
  CheckCircle2,
  Circle,
  CircleHelp,
  ClipboardCheck,
  Compass,
  MessageSquareText,
  Send,
  ShieldCheck,
  Sparkles,
} from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { Textarea } from "@/components/ui/textarea";
import { GlassCard } from "@/components/yatta/primitives";
import { RestaurantScene } from "@/features/mobimedical/gaming/components/restaurant-scene";
import type { SceneLoadMetrics } from "@/features/mobimedical/gaming/use-game-scene-assets";
import { ModeBadge } from "@/features/mobimedical/gaming/components/gaming-views";
import { useEssentialModePreference } from "@/features/mobimedical/gaming/essential-mode-preference";
import { getMissionEvaluation, type MissionActionInput } from "@/features/mobimedical/gaming/mission-engine";
import type { SceneVisualCommand } from "@/features/mobimedical/gaming/runtime/runtime-events";
import type { GameDifficulty, GameProfileSummary, GameSession } from "@/features/mobimedical/gaming/types";
import { cn } from "@/lib/utils";

type MissionPlayViewProps = {
  missionId: string;
  difficulty: GameDifficulty;
  profile: GameProfileSummary;
};

function createIdempotencyKey() {
  return typeof crypto !== "undefined" && "randomUUID" in crypto
    ? crypto.randomUUID()
    : `${Date.now()}-${Math.random().toString(36).slice(2, 14)}`;
}

export function MissionPlayView({ missionId, difficulty, profile }: MissionPlayViewProps) {
  const [gameSession, setGameSession] = useState<GameSession | null>(null);
  const [feedback, setFeedback] = useState("");
  const [error, setError] = useState("");
  const [pending, setPending] = useState(false);
  const [freeResponse, setFreeResponse] = useState("");
  const [mobilePanel, setMobilePanel] = useState("conversation");
  const [sceneCommand, setSceneCommand] = useState<SceneVisualCommand | null>(null);
  const { essentialMode, setEssentialMode } = useEssentialModePreference();
  const prefersReducedMotion = useReducedMotion() ?? false;
  const localCheckpointKey = `yatta:gamedata:${missionId}:checkpoint`;

  useEffect(() => {
    if (profile.preferredMode === "essential") setEssentialMode(true);
  }, [profile.preferredMode, setEssentialMode]);

  useEffect(() => {
    let active = true;
    async function startMission() {
      try {
        let localCheckpoint: { discoveredClueIds: string[]; selectedActionIds: string[] } | undefined;
        try {
          const stored = localStorage.getItem(localCheckpointKey);
          if (stored) localCheckpoint = JSON.parse(stored) as typeof localCheckpoint;
        } catch {
          localCheckpoint = undefined;
        }
        const response = await fetch("/api/gaming/sessions", {
          method: "POST",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ missionId, mode: "campaign", difficulty, localCheckpoint }),
        });
        const payload = await response.json().catch(() => ({}));
        if (!active) return;
        if (!response.ok) {
          setError(typeof payload.error === "string" ? payload.error : "Não foi possível iniciar a missão.");
          return;
        }
        setGameSession(payload.session as GameSession);
      } catch {
        if (active) setError("A conexão foi interrompida. Tente iniciar a missão novamente.");
      }
    }
    void startMission();
    return () => { active = false; };
  }, [difficulty, localCheckpointKey, missionId]);

  useEffect(() => {
    if (!gameSession) return;
    localStorage.setItem(localCheckpointKey, JSON.stringify({
      discoveredClueIds: gameSession.state.discoveredClueIds,
      selectedActionIds: gameSession.state.selectedActionIds,
    }));
    if (gameSession.status === "completed") localStorage.removeItem(localCheckpointKey);
  }, [gameSession, localCheckpointKey]);

  const evaluation = useMemo(
    () => gameSession?.status === "completed"
      ? getMissionEvaluation(gameSession.state, gameSession.missionDefinition)
      : undefined,
    [gameSession]
  );

  const dispatchAction = useCallback(async (action: MissionActionInput) => {
    if (!gameSession || pending || gameSession.status !== "in_progress") return;
    setPending(true);
    setError("");
    const confidenceBefore = gameSession.state.confidence;
    try {
      const response = await fetch(`/api/gaming/sessions/${gameSession.id}/actions`, {
        method: "POST",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ action, idempotencyKey: createIdempotencyKey() }),
      });
      const payload = await response.json().catch(() => ({}));
      if (!response.ok) {
        setError(typeof payload.error === "string" ? payload.error : "Não foi possível registrar essa decisão.");
        return;
      }
      const nextSession = payload.session as GameSession;
      setGameSession(nextSession);
      if (action.type === "dialogue" || action.type === "free_response") {
        const confidenceDelta = nextSession.state.confidence - confidenceBefore;
        setSceneCommand({
          type: "npcReaction",
          npcId: "marina-rocha",
          reaction: confidenceDelta >= 6 ? "positive" : confidenceDelta < 0 ? "concerned" : "neutral",
        });
      } else if (action.type === "complete") {
        setSceneCommand({ type: "exitDialogue" });
      }
      setFeedback(typeof payload.customerResponse === "string" ? payload.customerResponse : typeof payload.feedback === "string" ? payload.feedback : "Decisão registrada.");
    } catch {
      setError("A ação não foi salva. Seu checkpoint anterior continua protegido.");
    } finally {
      setPending(false);
    }
  }, [gameSession, pending]);

  const handleSceneClue = useCallback((clueId: string) => {
    if (!gameSession?.state.discoveredClueIds.includes(clueId)) void dispatchAction({ type: "inspect", clueId });
  }, [dispatchAction, gameSession?.state.discoveredClueIds]);

  const trackClientEvent = useCallback((eventName: "scene_loaded" | "scene_load_failed" | "game_fallback_activated" | "accessibility_mode_changed", metadata: Record<string, string | number | boolean> = {}) => {
    if (!gameSession) return;
    void fetch("/api/gaming/analytics", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ eventName, sessionId: gameSession.id, metadata: { missionId, ...metadata } }),
      keepalive: true,
    });
  }, [gameSession, missionId]);

  const activateFallback = useCallback(() => {
    setEssentialMode(true);
    setFeedback("O cenário 3D não está disponível neste dispositivo. O Modo Essencial foi ativado com a mesma avaliação.");
    trackClientEvent("scene_load_failed");
    trackClientEvent("game_fallback_activated");
  }, [setEssentialMode, trackClientEvent]);

  if (!gameSession) {
    return (
      <div className="grid min-h-[420px] place-items-center py-6 text-center">
        <div><p className="text-sm text-slate-400">{error || "Preparando missão e recuperando seu checkpoint..."}</p>{error ? <Button className="mt-4 rounded-2xl" onClick={() => location.reload()}>Tentar novamente</Button> : null}</div>
      </div>
    );
  }

  const mission = gameSession.missionDefinition;
  const guided = gameSession.difficulty === "guided";
  const cluesPanel = (
    <div>
      <div className="flex items-center justify-between gap-3"><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Pistas próximas</p><h2 className="mt-2 text-lg font-semibold text-white">Leia a operação</h2></div><Compass className="size-5 text-[#31C8CE]" /></div>
      <div className="mt-4 grid gap-2">
        {mission.clues.map((clue) => {
          const found = gameSession.state.discoveredClueIds.includes(clue.id);
          return (
            <Button key={clue.id} type="button" variant="outline" aria-label={`Investigar pista: ${clue.title}`} disabled={pending || found || gameSession.status !== "in_progress"} onClick={() => void dispatchAction({ type: "inspect", clueId: clue.id })} className="h-auto min-h-14 justify-start whitespace-normal rounded-2xl border-white/10 bg-white/[0.035] px-3 py-3 text-left text-sm">
              <span className={cn("mr-2 grid size-5 shrink-0 place-items-center rounded-full border", found ? "border-[#22C55E]/40 bg-[#22C55E]/15 text-[#86EFAC]" : "border-[#31C8CE]/35 text-[#A7F4F5]")}>{found ? <Check className="size-3" /> : <CircleHelp className="size-3" />}</span>
              <span><span className="block font-medium text-white">{clue.title}</span><span className="mt-1 block text-xs leading-4 text-slate-400">{found || guided ? clue.description : "Observe o cenário para revelar esta informação."}</span></span>
            </Button>
          );
        })}
      </div>
    </div>
  );
  const conversationPanel = (
    <div>
      <div className="flex items-center gap-3"><MessageSquareText className="size-5 text-[#31C8CE]" /><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Conversa com Marina</p><h2 className="mt-1 text-lg font-semibold text-white">Escolha ou escreva sua condução</h2></div></div>
      <div className="mt-4 max-h-64 space-y-3 overflow-y-auto pr-1" aria-live="polite">
        <div className="ml-auto max-w-[88%] rounded-2xl rounded-br-md bg-[#00A5BD]/15 p-3 text-sm leading-6 text-slate-200">{mission.openingMessage}</div>
        {gameSession.state.dialogueMoments.map((moment, index) => (
          <div key={`${moment.actionId}-${index}`} className="space-y-2">
            <div className="max-w-[88%] rounded-2xl rounded-bl-md border border-white/10 bg-white/[0.04] p-3 text-sm leading-6 text-slate-200">{moment.sellerMessage}</div>
            <div className="ml-auto max-w-[88%] rounded-2xl rounded-br-md bg-[#00A5BD]/15 p-3 text-sm leading-6 text-slate-200">{moment.customerMessage}</div>
          </div>
        ))}
      </div>
      {feedback ? <p role="status" className="mt-3 rounded-xl border border-[#31C8CE]/20 bg-[#00A5BD]/10 p-3 text-sm leading-6 text-[#D8E8EE]">{feedback}</p> : null}
      <div className="mt-4 grid gap-2">
        {mission.dialogueActions.map((action) => {
          const used = gameSession.state.selectedActionIds.includes(action.id);
          return <Button key={action.id} type="button" variant="outline" disabled={pending || used || gameSession.status !== "in_progress"} onClick={() => void dispatchAction({ type: "dialogue", actionId: action.id })} className="h-auto min-h-14 justify-start whitespace-normal rounded-2xl border-white/10 bg-white/[0.035] px-4 py-3 text-left"><span><span className="block text-sm font-medium text-white">{action.label}</span>{guided && action.spinStage ? <span className="mt-1 block text-xs uppercase text-[#A7F4F5]">{action.spinStage === "need" ? "Benefício esperado" : action.spinStage}</span> : null}</span></Button>;
        })}
      </div>
      <form className="mt-4" onSubmit={(event) => { event.preventDefault(); const message = freeResponse.trim(); if (!message) return; setFreeResponse(""); void dispatchAction({ type: "free_response", message }); }}>
        <label htmlFor="seller-free-response" className="text-sm font-medium text-white">Resposta livre</label>
        <Textarea id="seller-free-response" value={freeResponse} onChange={(event) => setFreeResponse(event.target.value)} maxLength={600} placeholder="Escreva como você falaria com Marina..." className="mt-2 min-h-24 resize-y rounded-2xl border-white/10 bg-white/[0.035]" />
        <Button type="submit" disabled={pending || freeResponse.trim().length < 3 || gameSession.status !== "in_progress"} className="mt-2 w-full rounded-2xl"><Send className="size-4" />Enviar resposta</Button>
      </form>
    </div>
  );
  const coachPanel = (
    <div>
      <div className="flex items-center gap-3"><ClipboardCheck className="size-5 text-[#31C8CE]" /><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#31C8CE]">Painel do consultor</p><h2 className="mt-1 text-lg font-semibold text-white">Sua leitura até aqui</h2></div></div>
      <div className="mt-4 grid gap-3">
        <div><div className="flex justify-between text-sm"><span className="text-slate-300">Confiança</span><span className="text-[#A7F4F5]">{gameSession.state.confidence}%</span></div><Progress className="mt-2 h-2 bg-white/10" value={gameSession.state.confidence} /></div>
        <div><div className="flex justify-between text-sm"><span className="text-slate-300">Paciência</span><span className="text-[#A7F4F5]">{gameSession.state.patience}%</span></div><Progress className="mt-2 h-2 bg-white/10" value={gameSession.state.patience} /></div>
      </div>
      {guided ? <div className="mt-5 grid grid-cols-2 gap-2">{(["situation", "problem", "implication", "need"] as const).map((stage) => <div key={stage} className={cn("rounded-xl border px-3 py-2 text-xs", gameSession.state.spinStages.includes(stage) ? "border-[#22C55E]/25 bg-[#22C55E]/10 text-[#BBF7D0]" : "border-white/10 bg-white/[0.03] text-slate-500")}>{stage === "need" ? "Benefício" : stage}</div>)}</div> : <p className="mt-5 text-sm leading-6 text-slate-400">No Modo Consultor, as etapas de diagnóstico aparecem apenas no debriefing.</p>}
      <div className="mt-5 rounded-2xl border border-white/10 bg-white/[0.035] p-3 text-sm leading-6 text-slate-300"><ShieldCheck className="mr-2 inline size-4 text-[#31C8CE]" />{gameSession.state.complianceStatus === "failed" ? "Risco crítico registrado. A nota será limitada." : gameSession.state.complianceStatus === "safe" ? "Limites de NR-1 explicados com segurança." : "Explique os limites de NR-1 antes de concluir."}</div>
    </div>
  );

  return (
    <div className="grid gap-4 py-4 sm:gap-6 sm:py-6">
      <section className="relative -mx-4 overflow-hidden bg-[#020B14] sm:mx-0 sm:rounded-[20px]" aria-label="Cena da missão">
        <RestaurantScene clues={mission.clues} discoveredClueIds={gameSession.state.discoveredClueIds} essentialMode={essentialMode} reducedMotion={prefersReducedMotion} qualityPreference={profile.qualityPreference} visualCommand={sceneCommand} onClueInteract={handleSceneClue} onNpcApproach={() => { setMobilePanel("conversation"); setFeedback("Marina está pronta. Escolha uma condução ou escreva sua resposta."); }} onSceneLoaded={(metrics: SceneLoadMetrics) => trackClientEvent("scene_loaded", { mode: metrics.mode, quality: metrics.quality, loadTimeMs: metrics.loadTimeMs, firstInteractiveFrameMs: metrics.firstInteractiveFrameMs ?? metrics.loadTimeMs, fallbackReason: metrics.fallbackReason })} onWebGlUnavailable={activateFallback} />
        <div className="absolute left-3 top-3 z-30"><Button asChild variant="outline" className="rounded-2xl border-white/15 bg-[#03111D]/78 backdrop-blur"><Link href={`/app/gaming/missoes/${missionId}`}><ArrowLeft className="size-4" />Briefing</Link></Button></div>
        <div className="absolute right-3 top-3 z-30 flex flex-wrap justify-end gap-1.5"><ModeBadge mode={gameSession.mode} /><Badge variant="outline">{guided ? "Guiado" : "Consultor"}</Badge><Badge variant={gameSession.state.complianceStatus === "failed" ? "destructive" : "outline"}>{gameSession.state.complianceStatus === "safe" ? "Compliance seguro" : gameSession.state.complianceStatus === "failed" ? "Risco crítico" : "Em análise"}</Badge></div>
        <div className="pointer-events-none absolute inset-x-0 top-0 flex items-start justify-between gap-3 bg-gradient-to-b from-[#020B14]/90 to-transparent px-4 pb-8 pt-20 sm:px-5"><div><p className="text-xs font-semibold uppercase tracking-[0.16em] text-[#A7F4F5]">Missão atual</p><h1 className="mt-1 text-lg font-semibold text-white sm:text-2xl">{mission.title}</h1></div><div className="rounded-xl border border-white/10 bg-[#06172C]/85 px-3 py-2 text-right"><p className="text-[11px] text-slate-400">Confiança</p><p className="font-semibold text-[#A7F4F5]">{gameSession.state.confidence}/100</p></div></div>
        <div className="absolute left-5 top-40 z-20 hidden w-72 rounded-2xl border border-[#31C8CE]/20 bg-[#03111D]/82 p-4 shadow-xl backdrop-blur-xl md:block">
          <p className="text-[11px] font-semibold uppercase tracking-[0.16em] text-[#79F3F4]">Objetivos da missão</p>
          <div className="mt-3 grid gap-3 text-sm text-slate-200">
            {[
              { label: "Converse com Marina", done: gameSession.state.dialogueMoments.length > 0 },
              { label: "Identifique dois gargalos", done: gameSession.state.discoveredClueIds.length >= 2 },
              { label: "Combine o próximo passo", done: gameSession.state.nextStepConfirmed },
            ].map((objective) => (
              <div key={objective.label} className="flex items-center gap-2.5">
                {objective.done ? <CheckCircle2 className="size-4 shrink-0 text-[#22C55E]" /> : <Circle className="size-4 shrink-0 text-slate-500" />}
                <span>{objective.label}</span>
              </div>
            ))}
          </div>
        </div>
        <div className="absolute bottom-3 right-3 z-30"><Button type="button" variant="outline" className="rounded-xl border-white/15 bg-[#06172C]/85 text-xs backdrop-blur" onClick={() => { setEssentialMode(!essentialMode); trackClientEvent("accessibility_mode_changed"); }}>{essentialMode ? "Ativar cenário visual" : "Modo Essencial"}</Button></div>
      </section>

      {error ? <p role="alert" className="rounded-2xl border border-[#EF4444]/25 bg-[#EF4444]/10 p-4 text-sm text-[#FCA5A5]">{error}</p> : null}

      <Tabs value={mobilePanel} onValueChange={setMobilePanel} className="xl:hidden">
        <TabsList className="sticky bottom-[calc(5rem+env(safe-area-inset-bottom))] z-20 grid h-12 w-full grid-cols-3 border border-white/10 bg-[#071426]/95 p-1 backdrop-blur">
          <TabsTrigger value="clues"><Compass className="size-4" />Pistas</TabsTrigger>
          <TabsTrigger value="conversation"><MessageSquareText className="size-4" />Conversa</TabsTrigger>
          <TabsTrigger value="coach"><Sparkles className="size-4" />Painel</TabsTrigger>
        </TabsList>
        <TabsContent value="clues"><GlassCard className="p-5">{cluesPanel}</GlassCard></TabsContent>
        <TabsContent value="conversation"><GlassCard className="p-5">{conversationPanel}</GlassCard></TabsContent>
        <TabsContent value="coach"><GlassCard className="p-5">{coachPanel}</GlassCard></TabsContent>
      </Tabs>

      <section className="hidden gap-5 xl:grid xl:grid-cols-[0.78fr_1.22fr_0.78fr]">
        <GlassCard className="p-5">{cluesPanel}</GlassCard>
        <GlassCard className="p-5">{conversationPanel}</GlassCard>
        <GlassCard className="p-5">{coachPanel}</GlassCard>
      </section>

      {gameSession.status === "in_progress" ? <Button type="button" disabled={pending} onClick={() => void dispatchAction({ type: "complete" })} className="sticky bottom-[calc(5rem+env(safe-area-inset-bottom))] z-20 h-12 w-full rounded-2xl shadow-xl xl:static xl:ml-auto xl:w-auto"><ClipboardCheck className="size-4" />Encerrar e analisar</Button> : null}

      {evaluation ? (
        <section className={cn("rounded-[20px] border p-5 sm:p-6", evaluation.successful ? "border-[#22C55E]/30 bg-[#22C55E]/[0.07]" : "border-[#F59E0B]/30 bg-[#F59E0B]/[0.07]")}>
          <div className="flex flex-col gap-4 sm:flex-row sm:items-center sm:justify-between"><div><div className="flex items-center gap-2 text-sm text-[#A7F4F5]"><BadgeCheck className="size-5" /><span>{evaluation.successful ? "Missão bem conduzida" : "Prática concluída"}</span></div><h2 className="mt-2 text-2xl font-semibold text-white">Score {evaluation.scoreTotal}/100</h2><p className="mt-2 text-sm leading-6 text-slate-300">Checkpoint, competências e histórico foram salvos.</p></div><Button asChild className="rounded-2xl"><Link href={`/app/gaming/missoes/${missionId}/resultado?session=${gameSession.id}`}>Ver debriefing</Link></Button></div>
        </section>
      ) : null}
    </div>
  );
}
