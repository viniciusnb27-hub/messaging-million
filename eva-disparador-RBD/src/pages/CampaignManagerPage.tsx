import { useEffect } from "react";
import { useNavigate, useSearchParams } from "react-router-dom";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { Mail, MessageCircle, Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Progress } from "@/components/ui/progress";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { GlassCard, StatusBadge } from "@/components/eva";
import {
  DirectoriaPageHeader,
  EmptyDataState,
  ErrorDataState,
  LoadingState,
} from "@/components/eva/ds";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import {
  fetchCampaignList,
  looseDb,
  type CampaignListItem,
  type CampaignMetricRow,
} from "@/lib/eva/campaigns/campaign-actions-client";
import {
  SIMPLE_STATUS_TONE,
  campaignNumbers,
  canArchive,
  formatCount,
  simpleStatus,
  splitByTab,
  statusLabel,
  type CampaignKind,
} from "@/lib/eva/campaigns/campaign-home";
import { ArchiveCampaignButton } from "@/components/eva/campaigns/ArchiveCampaignButton";
import { DisparoHojePanel } from "@/components/eva/campaigns/DisparoHojePanel";
import { fetchLotesOverview } from "@/lib/eva/campaigns/campanhas-lotes";
import { CampaignLotesPanel } from "@/components/eva/campaigns/CampaignLotesPanel";
import { CampaignDetail } from "@/components/eva/campaigns/CampaignDetail";
import { NewCampaignWizard } from "@/components/eva/campaigns/NewCampaignWizard";
import { BibliotecaMensagens } from "@/components/eva/campaigns/message-library/BibliotecaMensagens";

type AbaCampanhas = "active" | "completed" | "library" | "cities";

function abaDaUrl(valor: string | null): AbaCampanhas {
  if (valor === "concluidas") return "completed";
  if (valor === "biblioteca") return "library";
  if (valor === "cidades") return "cities";
  return "active";
}

function urlDaAba(aba: string): string | null {
  if (aba === "completed") return "concluidas";
  if (aba === "library") return "biblioteca";
  if (aba === "cities") return "cidades";
  return null;
}

/** A empresa da sessão; sem escolha salva, a primeira em que a pessoa é membro ativo. */
function useEmpresaId(userId: string | undefined) {
  return useQuery({
    queryKey: ["eva", "campaigns", "empresa", userId],
    enabled: Boolean(userId),
    queryFn: async () => {
      const selected = getSelectedEmpresaId(userId);
      if (selected) return selected;
      const { data } = await looseDb
        .from("crm_empresa_members")
        .select("empresa_id")
        .eq("user_id", userId)
        .eq("active", true)
        .limit(1);
      return ((data ?? []) as Array<{ empresa_id: string }>)[0]?.empresa_id ?? null;
    },
  });
}

function CampaignCard({
  item,
  metrics,
  onOpen,
  onArchived,
}: {
  item: CampaignListItem;
  metrics?: CampaignMetricRow;
  onOpen: () => void;
  onArchived: () => void;
}) {
  const simple = simpleStatus(item);
  const numbers = campaignNumbers(item.totalContacts, metrics);
  const ChannelIcon = item.kind === "email" ? Mail : MessageCircle;
  return (
    <GlassCard
      as="article"
      className="flex flex-col gap-4 p-4 transition-colors hover:border-primary/30 sm:p-5"
    >
      <button
        type="button"
        onClick={onOpen}
        className="flex flex-col gap-3 text-left"
        data-testid="campaign-card"
      >
        <div className="flex items-start justify-between gap-3">
          <h2 className="min-w-0 break-words font-semibold leading-snug">{item.name}</h2>
          <StatusBadge tone={SIMPLE_STATUS_TONE[simple]} className="shrink-0">
            {statusLabel(item)}
          </StatusBadge>
        </div>
        <p className="flex items-center gap-1.5 text-xs text-muted-foreground">
          <ChannelIcon className="h-3.5 w-3.5" aria-hidden />
          {item.kind === "email" ? "E-mail" : "WhatsApp"}
          {item.agentName ? ` · ${item.agentName}` : ""}
        </p>
        {item.kind === "whatsapp" ? (
          <>
            <dl className="grid grid-cols-1 gap-2 sm:grid-cols-2 xl:grid-cols-3 text-center">
              <div>
                <dt className="text-[11px] text-muted-foreground">Enviadas</dt>
                <dd className="font-semibold">{formatCount(numbers.sent)}</dd>
              </div>
              <div>
                <dt className="text-[11px] text-muted-foreground">Respostas</dt>
                <dd className="font-semibold">{formatCount(numbers.replies)}</dd>
              </div>
              <div>
                <dt className="text-[11px] text-muted-foreground">Vendas</dt>
                <dd className="font-semibold">{formatCount(numbers.sales)}</dd>
              </div>
            </dl>
            {simple === "running" || numbers.sent > 0 ? (
              <Progress
                value={numbers.progress}
                className="h-1.5"
                aria-label="Progresso do envio"
              />
            ) : null}
          </>
        ) : null}
      </button>
      {canArchive(item) ? (
        <div className="-mb-1 flex justify-end border-t border-border/40 pt-2">
          <ArchiveCampaignButton
            campaignId={item.id}
            kind={item.kind}
            name={item.name}
            compact
            onArchived={onArchived}
          />
        </div>
      ) : null}
    </GlassCard>
  );
}

export default function CampaignManagerPage() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [params, setParams] = useSearchParams();
  const user = useAuthStore((state) => state.user);
  const empresa = useEmpresaId(user?.id);
  const empresaId = empresa.data ?? null;

  useEffect(() => {
    if (window.location.hash === "#lead-vault") {
      navigate("/crm/lead-vault", { replace: true });
    }
  }, [navigate]);

  const list = useQuery({
    queryKey: ["eva", "campaigns", "list", empresaId],
    queryFn: () => fetchCampaignList(empresaId as string),
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
  });

  const openId = params.get("c");
  const openKind = (params.get("tipo") === "email" ? "email" : "whatsapp") as CampaignKind;
  const creating = params.get("nova") === "1";
  // Aba "Por cidade": só com a flag eva.campanhas_lotes_sequencia ligada para a empresa.
  const lotes = useQuery({
    queryKey: ["eva", "campaigns", "lotes", empresaId],
    queryFn: () => fetchLotesOverview(empresaId as string),
    enabled: Boolean(empresaId),
    refetchInterval: 15_000,
    retry: false,
  });
  const citiesEnabled = lotes.data?.sequenceEnabled === true;
  const requestedTab = abaDaUrl(params.get("aba"));
  const tab = requestedTab === "cities" && !citiesEnabled ? "active" : requestedTab;

  const go = (next: Record<string, string | null>) => {
    const updated = new URLSearchParams(params);
    for (const [key, value] of Object.entries(next)) {
      if (value === null) updated.delete(key);
      else updated.set(key, value);
    }
    setParams(updated);
  };
  const refresh = () => void queryClient.invalidateQueries({ queryKey: ["eva", "campaigns"] });

  if (creating && empresaId && user?.id) {
    return (
      <NewCampaignWizard
        empresaId={empresaId}
        userId={user.id}
        onClose={() => {
          refresh();
          go({ nova: null });
        }}
        onFinished={(id) => {
          refresh();
          go({ nova: null, c: id, tipo: null });
        }}
      />
    );
  }

  if (openId) {
    return (
      <div className="mx-auto max-w-4xl space-y-4 pb-8">
        {empresaId ? <DisparoHojePanel empresaId={empresaId} /> : null}
        <CampaignDetail
          campaignId={openId}
          kind={openKind}
          onBack={() => go({ c: null, tipo: null })}
        />
      </div>
    );
  }

  const groups = splitByTab(list.data?.items ?? []);
  const newButton = (
    <Button size="lg" className="w-full sm:w-auto" onClick={() => go({ nova: "1" })}>
      <Plus className="mr-2 h-5 w-5" aria-hidden /> Nova campanha
    </Button>
  );

  const renderGrid = (items: CampaignListItem[], empty: ReactNode) =>
    items.length === 0 ? (
      empty
    ) : (
      <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
        {items.map((item) => (
          <CampaignCard
            key={`${item.kind}-${item.id}`}
            item={item}
            metrics={list.data?.metrics.get(item.id)}
            onOpen={() => go({ c: item.id, tipo: item.kind === "email" ? "email" : null })}
            onArchived={refresh}
          />
        ))}
      </div>
    );

  return (
    <div className="space-y-6 pb-8">
      <DirectoriaPageHeader
        title="Campanhas"
        description="Crie, acompanhe e ajuste as campanhas de vendas."
        actions={tab === "library" || tab === "cities" ? undefined : newButton}
      />

      {empresaId ? <DisparoHojePanel empresaId={empresaId} /> : null}

      {empresa.isLoading || (list.isLoading && tab !== "library") ? (
        <LoadingState rows={3} label="Carregando campanhas" />
      ) : !empresaId ? (
        <EmptyDataState
          title="Nenhuma empresa liberada"
          description="Seu acesso ainda não está ligado a uma empresa."
        />
      ) : list.error && tab !== "library" ? (
        <ErrorDataState onRetry={() => void list.refetch()} />
      ) : (
        <Tabs value={tab} onValueChange={(value) => go({ aba: urlDaAba(value) })}>
          <TabsList className="grid h-auto w-full grid-cols-2 sm:inline-grid sm:w-auto sm:grid-flow-col sm:auto-cols-fr">
            <TabsTrigger value="active" className="min-h-11 sm:min-h-8">
              Ativas{list.data ? ` (${groups.active.length})` : ""}
            </TabsTrigger>
            {citiesEnabled ? (
              <TabsTrigger value="cities" className="min-h-11 sm:min-h-8">
                Por cidade
              </TabsTrigger>
            ) : null}
            <TabsTrigger value="completed" className="min-h-11 sm:min-h-8">
              Concluídas{list.data ? ` (${groups.completed.length})` : ""}
            </TabsTrigger>
            <TabsTrigger
              value="library"
              className="min-h-11 whitespace-normal text-center leading-tight sm:min-h-8 sm:whitespace-nowrap"
            >
              Biblioteca de mensagens
            </TabsTrigger>
          </TabsList>
          <TabsContent value="active" className="mt-4">
            {renderGrid(
              groups.active,
              <EmptyDataState
                title="Nenhuma campanha ativa"
                description="Monte a próxima campanha em 5 passos: produto, público, mensagem, envio e revisão."
                action={newButton}
              />,
            )}
          </TabsContent>
          {citiesEnabled ? (
            <TabsContent value="cities" className="mt-4">
              <CampaignLotesPanel empresaId={empresaId} />
            </TabsContent>
          ) : null}
          <TabsContent value="completed" className="mt-4">
            {renderGrid(
              groups.completed,
              <EmptyDataState
                title="Nenhuma campanha concluída ainda"
                description="Quando uma campanha terminar, ela fica guardada aqui com os números finais."
              />,
            )}
          </TabsContent>
          <TabsContent value="library" className="mt-4">
            <BibliotecaMensagens empresaId={empresaId} userId={user?.id ?? null} />
          </TabsContent>
        </Tabs>
      )}
    </div>
  );
}
