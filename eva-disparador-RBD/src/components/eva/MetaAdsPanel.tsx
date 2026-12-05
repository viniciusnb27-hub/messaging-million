import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Megaphone, RefreshCw } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Skeleton } from "@/components/ui/skeleton";
import {
  AlertDialog,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
} from "@/components/ui/alert-dialog";
import { GlassCard } from "@/components/eva";
import { businessDateOnly, businessDatePlusDays } from "@/lib/eva/business-date";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { formatCentsForInput, parseMoneyToCents } from "@/lib/eva/revenda-share-view";
import {
  ACTION_STATUS_LABEL,
  buildRecommendations,
  cancelMetaAction,
  confirmMetaAction,
  connectMetaAds,
  describeAction,
  fetchMetaAdsReport,
  requestMetaAction,
  saveMetaSettings,
  syncMetaAds,
  type MetaAction,
  type MetaAdsReport,
  type MetaCampaign,
  type MetaChild,
  type MetaRecommendation,
} from "@/lib/eva/meta-ads";

// Comercial → Aquisição: campanhas do Facebook e do Instagram. Leitura para o gestor;
// pausar, ativar e orçamento só para a Diretoria, sempre em dois passos (pedido + confirmação).

const money = (cents: number | null) => (cents === null ? "—" : formatMoneyCents(cents));
const parseReais = (value: string) => {
  const cents = parseMoneyToCents(value);
  return cents !== null && cents > 0 ? cents : null;
};

function Cell({ label, value }: { label: string; value: string }) {
  return (
    <div className="min-w-0">
      <p className="text-[11px] text-muted-foreground">{label}</p>
      <p className="truncate text-sm font-semibold tabular-nums">{value}</p>
    </div>
  );
}

function statusLabel(status: string | null) {
  if (status === "ACTIVE") return "Ativa";
  if (status === "PAUSED" || status === "CAMPAIGN_PAUSED" || status === "ADSET_PAUSED")
    return "Pausada";
  if (status === "ARCHIVED" || status === "DELETED") return "Arquivada";
  return status ?? "—";
}

function CampaignCard({
  c,
  diretoria,
  onAction,
}: {
  c: MetaCampaign;
  diretoria: boolean;
  onAction: (input: {
    campaign: MetaCampaign;
    action: MetaAction["action"];
    cents?: number;
  }) => void;
}) {
  const [budget, setBudget] = useState("");
  const active = c.effectiveStatus === "ACTIVE";
  return (
    <li className="space-y-2 rounded-xl border border-border/60 px-3 py-2">
      <div className="flex items-start justify-between gap-2">
        <p className="min-w-0 truncate text-sm font-medium">{c.name}</p>
        <span className="shrink-0 rounded-full border border-border/60 px-2 text-[11px]">
          {statusLabel(c.effectiveStatus ?? c.status)}
        </span>
      </div>
      <div className="grid grid-cols-3 gap-2 sm:grid-cols-6">
        <Cell label="Gasto" value={money(c.spendCents)} />
        <Cell label="Impressões" value={c.impressions.toLocaleString("pt-BR")} />
        <Cell label="Cliques" value={c.clicks.toLocaleString("pt-BR")} />
        <Cell label="CTR" value={c.ctr === null ? "—" : `${c.ctr.toFixed(2)}%`} />
        <Cell label="CPC" value={money(c.cpcCents)} />
        <Cell label="Contatos (Meta)" value={String(c.metaLeads)} />
        <Cell label="Conversões (Meta)" value={String(c.metaConversions)} />
        <Cell label="Contatos (Eva)" value={String(c.leads)} />
        <Cell label="Vendas" value={String(c.sales)} />
        <Cell label="Receita" value={money(c.revenueCents)} />
        <Cell label="CPL" value={money(c.cplCents)} />
        <Cell label="CAC" value={money(c.cacCents)} />
        <Cell label="ROAS" value={c.roas === null ? "—" : `${c.roas.toFixed(2)}x`} />
        <Cell label="Orçamento/dia" value={money(c.dailyBudgetCents)} />
      </div>
      {diretoria ? (
        <div className="flex flex-wrap items-center gap-2 pt-1">
          <Button
            size="sm"
            variant="outline"
            className="min-h-10"
            onClick={() => onAction({ campaign: c, action: active ? "pause" : "activate" })}
          >
            {active ? "Pausar" : "Ativar"}
          </Button>
          {c.dailyBudgetCents !== null && c.dailyBudgetCents > 0 ? (
            <form
              className="flex items-center gap-2"
              onSubmit={(event) => {
                event.preventDefault();
                const cents = parseReais(budget);
                if (cents === null) return toast.error("Informe o novo orçamento em reais.");
                onAction({ campaign: c, action: "set_daily_budget", cents });
              }}
            >
              <Input
                value={budget}
                onChange={(e) => setBudget(e.target.value)}
                placeholder="Novo orçamento/dia (R$)"
                inputMode="decimal"
                aria-label={`Novo orçamento diário de ${c.name}`}
                className="h-10 w-44"
              />
              <Button size="sm" type="submit" className="min-h-10">
                Mudar orçamento
              </Button>
            </form>
          ) : null}
        </div>
      ) : null}
    </li>
  );
}

function ChildList({ title, rows }: { title: string; rows: MetaChild[] }) {
  if (!rows.length) return null;
  return (
    <details className="rounded-xl border border-border/60 p-3">
      <summary className="min-h-9 cursor-pointer text-sm font-medium">
        {title} ({rows.length})
      </summary>
      <ul className="space-y-2 pt-2">
        {rows.slice(0, 50).map((r) => (
          <li
            key={r.id}
            className="grid grid-cols-2 gap-2 border-t border-border/40 pt-2 sm:grid-cols-6"
          >
            <p className="col-span-2 truncate text-sm sm:col-span-2">
              {r.name}{" "}
              <span className="text-xs text-muted-foreground">
                · {statusLabel(r.effectiveStatus)}
              </span>
            </p>
            <Cell label="Gasto" value={money(r.spendCents)} />
            <Cell label="CTR" value={r.ctr === null ? "—" : `${r.ctr.toFixed(2)}%`} />
            <Cell label="CPC" value={money(r.cpcCents)} />
            <Cell label="Contatos (Meta)" value={String(r.metaLeads)} />
          </li>
        ))}
      </ul>
    </details>
  );
}

function SettingsForm({ empresaId, report }: { empresaId: string; report: MetaAdsReport }) {
  const queryClient = useQueryClient();
  const [max, setMax] = useState(formatCentsForInput(report.settings.maxDailyBudgetCents));
  const [pct, setPct] = useState(String(report.settings.maxIncreasePct));
  const save = useMutation({
    mutationFn: () => {
      const cents = parseReais(max);
      const step = Number(pct);
      if (cents === null || !Number.isInteger(step)) throw new Error("Confira os valores.");
      return saveMetaSettings({ empresaId, maxDailyBudgetCents: cents, maxIncreasePct: step });
    },
    onSuccess: () => {
      toast.success("Limites salvos.");
      void queryClient.invalidateQueries({ queryKey: ["eva-meta-ads"] });
    },
    onError: (error) =>
      toast.error(error instanceof Error ? error.message : "Não foi possível salvar."),
  });
  return (
    <details className="rounded-xl border border-border/60 p-3">
      <summary className="min-h-9 cursor-pointer text-sm font-medium">Limites de orçamento</summary>
      <form
        className="grid grid-cols-1 gap-2 pt-2 sm:grid-cols-3"
        onSubmit={(event) => {
          event.preventDefault();
          save.mutate();
        }}
      >
        <label className="text-xs text-muted-foreground">
          Máximo por campanha/dia (R$)
          <Input
            value={max}
            onChange={(e) => setMax(e.target.value)}
            inputMode="decimal"
            className="h-10"
          />
        </label>
        <label className="text-xs text-muted-foreground">
          Aumento máximo de uma vez (%)
          <Input
            value={pct}
            onChange={(e) => setPct(e.target.value)}
            inputMode="numeric"
            className="h-10"
          />
        </label>
        <Button type="submit" disabled={save.isPending} className="min-h-10 self-end">
          Salvar limites
        </Button>
      </form>
    </details>
  );
}

export function MetaAdsPanel({ empresaId }: { empresaId: string | null | undefined }) {
  const queryClient = useQueryClient();
  const [days, setDays] = useState(30);
  const [pending, setPending] = useState<MetaAction | null>(null);
  const end = businessDateOnly();
  const start = businessDatePlusDays(-(days - 1));
  const query = useQuery({
    queryKey: ["eva-meta-ads", empresaId, start, end],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    queryFn: () => fetchMetaAdsReport(empresaId as string, start, end),
  });
  const refresh = () => {
    void queryClient.invalidateQueries({ queryKey: ["eva-meta-ads"] });
    void queryClient.invalidateQueries({ queryKey: ["eva-roas"] });
  };
  const onError = (error: unknown) =>
    toast.error(error instanceof Error ? error.message : "Não foi possível concluir.");

  const sync = useMutation({
    mutationFn: () => syncMetaAds(empresaId as string),
    onSuccess: () => {
      toast.success("Dados da Meta atualizados.");
      refresh();
    },
    onError,
  });
  const connect = useMutation({
    mutationFn: () => connectMetaAds(empresaId as string),
    onSuccess: () => {
      toast.success("Conta da Meta conectada.");
      refresh();
    },
    onError,
  });
  const request = useMutation({
    mutationFn: (input: {
      objectId: string;
      action: MetaAction["action"];
      cents?: number;
      recommendation?: MetaRecommendation["code"];
    }) =>
      requestMetaAction({
        empresaId: empresaId as string,
        objectId: input.objectId,
        action: input.action,
        dailyBudgetCents: input.cents,
        recommendationCode: input.recommendation,
      }),
    onSuccess: (action) => {
      setPending(action);
      refresh();
    },
    onError,
  });
  const confirm = useMutation({
    mutationFn: (actionId: string) => confirmMetaAction(actionId),
    onSuccess: () => {
      toast.success("Feito na Meta.");
      setPending(null);
      refresh();
    },
    onError: (error) => {
      setPending(null);
      refresh();
      onError(error);
    },
  });
  const cancel = useMutation({
    mutationFn: (actionId: string) => cancelMetaAction(actionId),
    onSuccess: () => {
      setPending(null);
      refresh();
    },
    onError,
  });

  const report = query.data;
  const diretoria = Boolean(report?.access.diretoria && report.access.enabled);
  const recommendations = report ? buildRecommendations(report) : [];
  const hasAccount = Boolean(report?.assets.some((a) => a.kind === "ad_account"));

  return (
    <GlassCard className="space-y-3 p-4">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 className="flex items-center gap-2 text-sm font-semibold">
          <Megaphone className="size-4 text-primary" aria-hidden="true" />
          Campanhas Meta (Facebook e Instagram)
        </h2>
        <div className="flex flex-wrap gap-1" role="group" aria-label="Período">
          {[7, 30, 90].map((value) => (
            <Button
              key={value}
              size="sm"
              variant={days === value ? "default" : "outline"}
              onClick={() => setDays(value)}
              className="min-h-9"
            >
              {value} dias
            </Button>
          ))}
        </div>
      </div>

      {query.isLoading ? (
        <Skeleton className="h-32 w-full" />
      ) : query.isError || !report ? (
        <p className="text-sm text-muted-foreground">
          Sem acesso às campanhas da Meta para este perfil, ou a integração ainda não foi publicada.
        </p>
      ) : !report.access.enabled ? (
        <p className="text-sm text-muted-foreground">
          A integração com a Meta está desligada. Para ligar, siga o passo a passo “Meta Ads na Eva”
          (criar o System User e o segredo) e peça para ligar a chave eva.meta_ads.
        </p>
      ) : (
        <>
          <div className="flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
            <span>
              Última leitura:{" "}
              {report.settings.lastSyncAt
                ? new Date(report.settings.lastSyncAt).toLocaleString("pt-BR")
                : "nunca"}
            </span>
            <Button
              size="sm"
              variant="outline"
              className="min-h-9"
              disabled={sync.isPending}
              onClick={() => sync.mutate()}
            >
              <RefreshCw className="mr-1 size-3" aria-hidden="true" /> Atualizar agora
            </Button>
            {report.access.diretoria ? (
              <Button
                size="sm"
                variant="outline"
                className="min-h-9"
                disabled={connect.isPending}
                onClick={() => connect.mutate()}
              >
                {hasAccount ? "Reler contas e páginas" : "Conectar conta da Meta"}
              </Button>
            ) : null}
          </div>
          {report.assets.length ? (
            <p className="text-xs text-muted-foreground">
              {(["ad_account", "page", "instagram"] as const)
                .map((kind) => {
                  const names = report.assets
                    .filter((a) => a.kind === kind)
                    .map((a) => a.name ?? a.id);
                  const label = {
                    ad_account: "Contas de anúncio",
                    page: "Páginas",
                    instagram: "Instagram",
                  }[kind];
                  return names.length ? `${label}: ${names.join(", ")}` : null;
                })
                .filter(Boolean)
                .join(" · ")}
            </p>
          ) : null}

          {recommendations.length ? (
            <section className="space-y-2" aria-label="Sugestões">
              <h3 className="text-xs font-semibold uppercase text-muted-foreground">
                Sugestões da Eva
              </h3>
              <ul className="space-y-2">
                {recommendations.map((r, index) => (
                  <li
                    key={`${r.code}-${r.campaignId ?? index}`}
                    className="flex flex-col gap-2 rounded-xl border border-primary/30 bg-primary/5 px-3 py-2 sm:flex-row sm:items-center sm:justify-between"
                  >
                    <p className="text-sm">{r.text}</p>
                    {diretoria && r.proposal && r.campaignId ? (
                      <Button
                        size="sm"
                        className="min-h-10 shrink-0"
                        disabled={request.isPending}
                        onClick={() => {
                          const proposal = r.proposal;
                          if (!proposal || !r.campaignId) return;
                          request.mutate({
                            objectId: r.campaignId,
                            action: proposal.action,
                            cents:
                              proposal.action === "set_daily_budget" ? proposal.cents : undefined,
                            recommendation: r.code,
                          });
                        }}
                      >
                        Aprovar
                      </Button>
                    ) : null}
                  </li>
                ))}
              </ul>
              <p className="text-xs text-muted-foreground">
                São só sugestões. Nada muda na Meta sem a confirmação da Diretoria.
              </p>
            </section>
          ) : null}

          <ul className="space-y-2">
            {report.campaigns.length ? (
              report.campaigns.map((c) => (
                <CampaignCard
                  key={c.id}
                  c={c}
                  diretoria={diretoria}
                  onAction={({ campaign, action, cents }) =>
                    request.mutate({ objectId: campaign.id, action, cents })
                  }
                />
              ))
            ) : (
              <li className="text-sm text-muted-foreground">
                Nenhuma campanha com gasto neste período. Use “Atualizar agora” depois de conectar a
                conta.
              </li>
            )}
          </ul>
          {report.unmatched.leads > 0 ? (
            <p className="text-xs text-muted-foreground">
              Meta sem campanha identificada: {report.unmatched.leads} contatos,{" "}
              {report.unmatched.sales} vendas, {money(report.unmatched.revenueCents)}.
            </p>
          ) : null}
          {report.roiSource === "pendente" ? (
            <p className="text-xs text-muted-foreground">
              Contatos, vendas e receita da Eva aparecem quando o “Retorno por campanha” for
              publicado.
            </p>
          ) : null}
          <ChildList title="Conjuntos de anúncios" rows={report.adsets} />
          <ChildList title="Anúncios" rows={report.ads} />

          {report.actions.length ? (
            <details className="rounded-xl border border-border/60 p-3">
              <summary className="min-h-9 cursor-pointer text-sm font-medium">
                Histórico de mudanças
              </summary>
              <ul className="space-y-1 pt-2 text-xs">
                {report.actions.slice(0, 15).map((a) => (
                  <li
                    key={a.id}
                    className="flex flex-wrap justify-between gap-2 border-t border-border/40 pt-1"
                  >
                    <span className="min-w-0 truncate">
                      {a.objectName ?? a.objectId}: {describeAction(a)}
                    </span>
                    <span className="text-muted-foreground">
                      {ACTION_STATUS_LABEL[a.status]} ·{" "}
                      {new Date(a.requestedAt).toLocaleString("pt-BR")}
                    </span>
                  </li>
                ))}
              </ul>
            </details>
          ) : null}
          {diretoria && empresaId ? <SettingsForm empresaId={empresaId} report={report} /> : null}
          <p className="text-xs text-muted-foreground">
            CTR = cliques ÷ impressões. CPC = gasto ÷ cliques. CPL = gasto ÷ contatos da Eva. CAC =
            (gasto + IA) ÷ vendas. ROAS = receita ÷ gasto. Conversões da Meta incluem as enviadas
            pela Conversions API.
          </p>
        </>
      )}

      <AlertDialog
        open={pending !== null}
        onOpenChange={(open) => (open ? null : setPending(null))}
      >
        <AlertDialogContent>
          <AlertDialogHeader>
            <AlertDialogTitle>Confirmar na Meta?</AlertDialogTitle>
            <AlertDialogDescription>
              {pending
                ? `${pending.objectName ?? pending.objectId}: ${describeAction(pending)}.`
                : null}{" "}
              A mudança vale na hora no Facebook e no Instagram e fica registrada com o seu nome.
            </AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <AlertDialogCancel
              onClick={() => pending && cancel.mutate(pending.id)}
              disabled={confirm.isPending}
            >
              Cancelar
            </AlertDialogCancel>
            <Button
              disabled={confirm.isPending || !pending}
              onClick={() => pending && confirm.mutate(pending.id)}
              className="min-h-10"
            >
              Confirmar
            </Button>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
    </GlassCard>
  );
}
