import { useCallback, useEffect, useMemo, useState } from "react";
import { Clock3, Plus } from "lucide-react";
import { useSearchParams } from "react-router-dom";
import { EmptyState } from "@/components/eva";
import { NextActionSheet } from "@/components/eva/vender/NextActionSheet";
import { NovaVendaSheet } from "@/components/eva/vender/NovaVendaSheet";
import { TodayQueue } from "@/components/eva/vender/TodayQueue";
import { SellerLeadTimelineDialog } from "@/components/eva/SellerLeadTimelineDialog";
import { SellerOpportunityValueDialog } from "@/components/eva/SellerOpportunityValueDialog";
import { SellerStageDialog } from "@/components/eva/SellerStageDialog";
import { V11ReadModelError } from "@/components/eva/V11ReadModelState";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { formatMoneyCents, formatPercent } from "@/lib/eva/v11/format";
import { hasEvaV11Capability } from "@/lib/eva/v11/runtime";
import {
  TODAY_QUEUE_KEYS,
  type LeadCardModel,
  type TodayQueueKey,
} from "@/lib/eva/vender/contract";
import { usePublishSearchLeads } from "@/components/eva/vender/VenderWorkspaceShell";
import { useSellerFirstName } from "@/lib/eva/vender/seller-name";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import { countTodayQueues, useMonthHeader, useTodayQueues } from "@/lib/eva/vender/today-queues";
import { useAuthStore } from "@/stores/authStore";

type SheetTarget = { leadId: string; contactName: string; mode: "done" | "reschedule" };

/** Hoje: só o pendente, em 4 filas, com uma ação por cartão e a próxima ação em 1 toque. */
export default function VenderHojeV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const email = useAuthStore((state) => state.user?.email);
  const firstName = useSellerFirstName(userId, email);
  const empresaId = getSelectedEmpresaId(userId) ?? null;
  const runtime = useEvaV11Runtime();
  const canManageOpportunityValue = hasEvaV11Capability(runtime.data, "sales.proposal.manage");
  const canManageStage = hasEvaV11Capability(runtime.data, "sales.pipeline.manage");

  const { queues, actionItems, postsaleEnabled, isLoading, isError, refetch } =
    useTodayQueues(empresaId);
  const month = useMonthHeader(empresaId);
  const { pin } = useOpenLeads();

  const [searchParams, setSearchParams] = useSearchParams();
  // "?nova=1": a busca global (Ctrl+K) pede a venda nova e cai aqui.
  const [novaVendaOpen, setNovaVendaOpen] = useState(searchParams.get("nova") === "1");
  const [target, setTarget] = useState<SheetTarget | null>(null);

  useEffect(() => {
    if (searchParams.get("nova") !== "1") return;
    setNovaVendaOpen(true);
    setSearchParams({}, { replace: true });
  }, [searchParams, setSearchParams]);

  // J / K andam entre os cartões; Enter abre o link em foco (comportamento nativo).
  useEffect(() => {
    const onKey = (event: KeyboardEvent) => {
      if (event.ctrlKey || event.metaKey || event.altKey) return;
      const key = event.key.toLowerCase();
      if (key !== "j" && key !== "k") return;
      const el = event.target as HTMLElement | null;
      if (el?.closest("input, textarea, select, [contenteditable='true'], [role='dialog']")) return;
      const links = Array.from(document.querySelectorAll<HTMLElement>("[data-lead-link]"));
      if (links.length === 0) return;
      const at = links.indexOf(document.activeElement as HTMLElement);
      const next =
        key === "j" ? Math.min(links.length - 1, at + 1) : Math.max(0, at <= 0 ? 0 : at - 1);
      event.preventDefault();
      links[next]?.focus();
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  const visibleKeys = useMemo<TodayQueueKey[]>(
    () => TODAY_QUEUE_KEYS.filter((key) => key !== "postsale" || postsaleEnabled),
    [postsaleEnabled],
  );
  const allCards = useMemo(() => visibleKeys.flatMap((key) => queues[key]), [visibleKeys, queues]);
  usePublishSearchLeads(allCards);
  const total = countTodayQueues({
    ...queues,
    postsale: postsaleEnabled ? queues.postsale : [],
  });

  const openLead = useCallback(
    (lead: Pick<LeadCardModel, "leadId" | "contactName" | "productCode">) =>
      pin({ leadId: lead.leadId, name: lead.contactName, productCode: lead.productCode }),
    [pin],
  );

  const reschedule = useCallback(
    (card: LeadCardModel) =>
      setTarget({ leadId: card.leadId, contactName: card.contactName, mode: "reschedule" }),
    [],
  );

  const renderMenu = useCallback(
    (card: LeadCardModel) => {
      if (!empresaId) return null;
      const item = actionItems.find((entry) => entry.leadId === card.leadId);
      return (
        <>
          <Button
            type="button"
            size="sm"
            variant="outline"
            className="min-h-11"
            onClick={() =>
              setTarget({ leadId: card.leadId, contactName: card.contactName, mode: "done" })
            }
          >
            Marcar como feito
          </Button>
          {item ? (
            <>
              <SellerStageDialog empresaId={empresaId} item={item} canManage={canManageStage} />
              <SellerOpportunityValueDialog
                empresaId={empresaId}
                item={item}
                canManage={canManageOpportunityValue}
              />
              <SellerLeadTimelineDialog empresaId={empresaId} item={item} />
            </>
          ) : null}
        </>
      );
    },
    [empresaId, actionItems, canManageStage, canManageOpportunityValue],
  );

  const hasGoal = month.goalCents > 0 && month.percent !== null;
  const goalPercent = hasGoal ? Math.min(100, Math.max(0, month.percent ?? 0)) : 0;
  const nowMs = Date.now();
  const attendCards = ["transferred", "due", "postsale"]
    .filter((key) => visibleKeys.includes(key as TodayQueueKey))
    .flatMap((key) => queues[key as TodayQueueKey]);
  const overdueNow = attendCards.filter(
    (card) => card.dueAt !== null && new Date(card.dueAt).getTime() < nowMs,
  ).length;
  const today = new Date().toLocaleDateString("pt-BR", {
    weekday: "long",
    day: "numeric",
    month: "long",
  });
  const pill = "rounded-[1.35rem] border border-eva-v-border bg-card px-4 py-3";

  return (
    <div className="space-y-5 pb-28 sm:pb-24">
      <header className="space-y-4">
        <div>
          <p className="text-2xl font-semibold text-foreground">
            {firstName ? `Olá, ${firstName}` : "Olá"}
          </p>
          <p className="text-sm text-muted-foreground">{today}</p>
        </div>
        <div className="grid gap-3 sm:grid-cols-3">
          <div className={pill}>
            <p className="text-xs uppercase tracking-wide text-muted-foreground">Meta do mês</p>
            {month.isLoading ? (
              <Skeleton className="mt-2 h-6 w-32" />
            ) : hasGoal ? (
              <>
                <p className="mt-1 text-sm tabular-nums text-foreground">
                  <span className="text-lg font-semibold">{formatPercent(month.percent ?? 0)}</span>{" "}
                  · {formatMoneyCents(month.actualCents)} de {formatMoneyCents(month.goalCents)}
                </p>
                <div
                  role="progressbar"
                  aria-label="Meta do mês"
                  aria-valuemin={0}
                  aria-valuemax={100}
                  aria-valuenow={Math.round(goalPercent)}
                  className="mt-2 h-1 overflow-hidden rounded-full bg-eva-v-action-soft"
                >
                  <div
                    className="h-full rounded-full bg-primary"
                    style={{ width: `${goalPercent}%` }}
                  />
                </div>
              </>
            ) : month.isError ? (
              <p className="mt-1 text-sm text-muted-foreground">
                Não foi possível carregar a meta agora.
              </p>
            ) : (
              <p className="mt-1 text-sm text-muted-foreground">
                Meta ainda não definida pela supervisão
              </p>
            )}
          </div>
          <div className={pill}>
            <p className="text-xs uppercase tracking-wide text-muted-foreground">
              Comissão prevista
            </p>
            {month.isLoading ? (
              <Skeleton className="mt-2 h-7 w-28" />
            ) : month.isError ? (
              <p className="mt-1 text-sm text-muted-foreground">Indisponível agora</p>
            ) : (
              <p className="mt-1 text-2xl font-semibold tabular-nums text-foreground">
                {month.commissionCents !== null ? formatMoneyCents(month.commissionCents) : "—"}
              </p>
            )}
            <p className="text-xs text-muted-foreground">no mês</p>
          </div>
          <div className={pill}>
            <p className="text-xs uppercase tracking-wide text-muted-foreground">
              Atendimentos agora
            </p>
            {isLoading ? (
              <Skeleton className="mt-2 h-7 w-16" />
            ) : (
              <p
                className="mt-1 text-2xl font-semibold tabular-nums text-foreground"
                aria-live="polite"
              >
                {attendCards.length}
              </p>
            )}
            {overdueNow > 0 ? (
              <p
                className="inline-flex items-center gap-1 text-xs text-foreground"
                aria-live="polite"
              >
                <Clock3 className="size-3.5 text-warning" aria-hidden="true" />
                {overdueNow} {overdueNow === 1 ? "atrasado" : "atrasados"}
              </p>
            ) : (
              <p className="text-xs text-muted-foreground">em dia</p>
            )}
          </div>
        </div>
      </header>

      {!empresaId ? (
        <EmptyState
          title="Escolha uma empresa para ver o seu dia"
          description="Selecione a empresa no topo da tela. Depois os seus contatos aparecem aqui."
        />
      ) : isLoading ? (
        <div className="space-y-3" role="status" aria-label="Carregando o seu dia">
          <Skeleton className="h-6 w-40" />
          <Skeleton className="h-[72px] w-full rounded-[1.35rem]" />
          <Skeleton className="h-[72px] w-full rounded-[1.35rem]" />
          <Skeleton className="h-[72px] w-full rounded-[1.35rem]" />
        </div>
      ) : isError ? (
        <V11ReadModelError
          message="Não foi possível carregar o seu dia. Tente novamente."
          onRetry={refetch}
        />
      ) : total === 0 ? (
        <EmptyState
          title="Tudo em dia"
          description="Nada pendente agora. Próximo passo: abra a Carteira e retome um cliente, ou comece uma venda nova."
          action={
            <Button type="button" className="min-h-11" onClick={() => setNovaVendaOpen(true)}>
              <Plus className="mr-2 h-4 w-4" aria-hidden="true" />
              Nova venda
            </Button>
          }
        />
      ) : (
        <div className="space-y-6">
          {visibleKeys.map((key) => (
            <TodayQueue
              key={key}
              queue={key}
              cards={queues[key]}
              defaultOpen={key !== "cooling"}
              onOpen={openLead}
              onReschedule={reschedule}
              renderMenu={renderMenu}
            />
          ))}
        </div>
      )}

      {empresaId ? (
        <NovaVendaSheet
          open={novaVendaOpen}
          onOpenChange={setNovaVendaOpen}
          empresaId={empresaId}
        />
      ) : null}

      {empresaId ? (
        <NextActionSheet
          open={target !== null}
          onOpenChange={(open) => {
            if (!open) setTarget(null);
          }}
          empresaId={empresaId}
          lead={target}
          mode={target?.mode ?? "done"}
        />
      ) : null}
    </div>
  );
}
