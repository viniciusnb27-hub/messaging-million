import { useState } from "react";
import { useNavigate } from "react-router-dom";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { MapPinned, Store } from "lucide-react";
import { EmptyState, ErrorState } from "@/components/eva/primitives";
import { NovaVendaSheet } from "@/components/eva/vender/NovaVendaSheet";
import { FieldLeadNote } from "@/components/eva/vender/campo/FieldLeadNote";
import { FieldMissionHeader } from "@/components/eva/vender/campo/FieldMissionHeader";
import { FieldQrPanel } from "@/components/eva/vender/campo/FieldQrPanel";
import { FieldSaleStatus } from "@/components/eva/vender/campo/FieldSaleStatus";
import { FieldSalesFooter } from "@/components/eva/vender/campo/FieldSalesFooter";
import { FieldVisitList } from "@/components/eva/vender/campo/FieldVisitList";
import { useOnline } from "@/components/eva/vender/campo/useOnline";
import { Button } from "@/components/ui/button";
import { Skeleton } from "@/components/ui/skeleton";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { venderLeadHref } from "@/lib/eva/vender/contract";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import {
  CAMPO_SEM_INTERNET,
  CampoOfflineError,
  fetchFieldMissionToday,
  fetchFieldSalesToday,
  fetchFieldSellerCode,
  fetchSaleStage,
  fieldCheckin,
  missionProducts,
  shouldHighlightQr,
  setFieldVisitStatus,
  type FieldPosition,
} from "@/lib/eva/vender/campo-client";
import {
  FLAG_VENDER_CAMPO,
  type FieldVisit,
  type FirstContactResult,
  type VisitStatus,
} from "@/lib/eva/vender/contract";

function errorText(cause: unknown): string {
  return cause instanceof CampoOfflineError
    ? CAMPO_SEM_INTERNET
    : "Não foi possível salvar agora. Tente de novo.";
}

function LoadingState() {
  return (
    <div className="space-y-4" role="status" aria-label="Carregando o Campo">
      <Skeleton className="h-40 w-full rounded-[1.35rem]" />
      <Skeleton className="h-14 w-full rounded-[1.35rem]" />
      <Skeleton className="h-48 w-full rounded-[1.35rem]" />
    </div>
  );
}

/** Modo Campo (vendedor externo, porta a porta). Pensado para o celular, na rua. */
export default function VenderCampoV11Page() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const online = useOnline();
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const flagOn = hasEvaV11Flag(runtime.data, FLAG_VENDER_CAMPO);
  const [saleOpen, setSaleOpen] = useState(false);
  const [actionError, setActionError] = useState<string | null>(null);
  const [lastSale, setLastSale] = useState<{ leadId: string; at: number } | null>(null);
  const [firstContact] = useState<FirstContactResult["status"] | null>(null);
  const [busyVisitId, setBusyVisitId] = useState<string | null>(null);

  const enabled = Boolean(empresaId && flagOn);
  const mission = useQuery({
    queryKey: ["vender-campo", "missao", empresaId],
    enabled,
    retry: false,
    queryFn: () => fetchFieldMissionToday(empresaId as string),
  });
  const sales = useQuery({
    queryKey: ["vender-campo", "vendas", empresaId],
    enabled,
    retry: false,
    queryFn: () => fetchFieldSalesToday(empresaId as string),
  });
  const sellerCode = useQuery({
    queryKey: ["vender-campo", "codigo", empresaId],
    enabled: enabled && Boolean(mission.data?.mission),
    retry: false,
    staleTime: 10 * 60_000,
    queryFn: fetchFieldSellerCode,
  });

  const saleStage = useQuery({
    queryKey: ["vender-campo", "etapa", empresaId, lastSale?.leadId],
    enabled: enabled && Boolean(lastSale),
    retry: false,
    refetchInterval: 15_000,
    queryFn: () => fetchSaleStage(empresaId as string, (lastSale as { leadId: string }).leadId),
  });
  const stage = saleStage.data ?? 0;
  // O QR sobe em destaque só quando a confirmação automática não sai (disabled ou opted_out).
  // O resultado vem da proposta (frente D); enquanto ela não o repassa, o QR fica como botão.
  const qrHighlight = shouldHighlightQr(firstContact);

  const refresh = () => queryClient.invalidateQueries({ queryKey: ["vender-campo"] });

  const checkin = useMutation({
    mutationFn: (input: { missionId: string; position: FieldPosition | null }) =>
      fieldCheckin(empresaId as string, input.missionId, input.position),
    onSuccess: () => {
      setActionError(null);
      void refresh();
    },
    onError: (cause) => setActionError(errorText(cause)),
  });

  const visitStatus = useMutation({
    mutationFn: (input: { visit: FieldVisit; status: VisitStatus }) =>
      setFieldVisitStatus(empresaId as string, input.visit.visitId, input.status),
    onMutate: (input) => setBusyVisitId(input.visit.visitId),
    onSuccess: () => {
      setActionError(null);
      void refresh();
    },
    onError: (cause) => setActionError(errorText(cause)),
    onSettled: () => setBusyVisitId(null),
  });

  // O título "Campo" vem da casca; aqui fica só o apoio de uma linha.
  const header = <p className="text-sm text-muted-foreground">Sua missão e as visitas de hoje.</p>;

  if (runtime.isLoading || (enabled && (mission.isLoading || sales.isLoading))) {
    return (
      <div className="space-y-6">
        {header}
        <LoadingState />
      </div>
    );
  }

  if (runtime.isError) {
    return (
      <div className="space-y-6">
        {header}
        <ErrorState
          title="Não foi possível carregar o Campo"
          description="Tente novamente em instantes. Se continuar, avise o seu supervisor."
          actions={[{ label: "Tentar novamente", onClick: () => void runtime.refetch() }]}
        />
      </div>
    );
  }

  if (!empresaId || !flagOn) {
    return (
      <div className="space-y-6">
        {header}
        <EmptyState
          icon={MapPinned}
          title="O modo Campo ainda não está liberado"
          description="Quando a sua equipe liberar, a missão do dia aparece aqui. Enquanto isso, use o Hoje."
          action={
            <Button variant="outline" className="min-h-11" onClick={() => navigate("/vender")}>
              Ir para o Hoje
            </Button>
          }
        />
      </div>
    );
  }

  if (mission.isError) {
    const offline = mission.error instanceof CampoOfflineError;
    return (
      <div className="space-y-6">
        {header}
        <ErrorState
          title={offline ? CAMPO_SEM_INTERNET : "Não foi possível carregar a missão"}
          description={
            offline
              ? "Confira o sinal do celular e tente de novo."
              : "Tente de novo em instantes. Se continuar, avise o seu supervisor."
          }
          actions={[{ label: "Tentar novamente", onClick: () => void mission.refetch() }]}
        />
      </div>
    );
  }

  const data = mission.data;
  if (!data?.mission) {
    return (
      <div className="space-y-6">
        {header}
        <EmptyState
          icon={MapPinned}
          title="Você não tem missão hoje"
          description="Quando o seu supervisor marcar uma missão, ela aparece aqui. Enquanto isso, veja as suas vendas no Hoje."
          action={
            <Button variant="outline" className="min-h-11" onClick={() => navigate("/vender")}>
              Ir para o Hoje
            </Button>
          }
        />
      </div>
    );
  }

  const products = missionProducts(data.mission.productCodes);
  const missionId = data.mission.missionId;

  return (
    <div className="mx-auto w-full max-w-2xl space-y-5 pb-8">
      {header}
      {!online ? (
        <p
          role="alert"
          className="rounded-[1.35rem] border border-warning/40 bg-warning/10 p-3 text-sm text-foreground"
        >
          {CAMPO_SEM_INTERNET}
        </p>
      ) : null}
      <FieldMissionHeader
        mission={data.mission}
        pending={checkin.isPending}
        error={actionError}
        onCheckin={(position) => checkin.mutate({ missionId, position })}
      />
      <Button
        size="lg"
        className="min-h-14 w-full bg-eva-v-action text-base text-eva-v-action-foreground hover:bg-eva-v-action/90 focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
        onClick={() => setSaleOpen(true)}
      >
        <Store className="mr-2 size-5" aria-hidden="true" />
        Venda na porta
      </Button>
      <FieldVisitList
        visits={data.visits}
        busyVisitId={busyVisitId}
        onStatus={(visit, status) => visitStatus.mutate({ visit, status })}
      />
      {lastSale ? (
        <FieldSaleStatus
          leadId={lastSale.leadId}
          stage={stage}
          loading={saleStage.isFetching}
          onDismiss={() => setLastSale(null)}
        />
      ) : null}
      <FieldQrPanel products={products} seller={sellerCode.data ?? null} highlight={qrHighlight} />
      {sales.data ? <FieldSalesFooter sales={sales.data} /> : null}
      <FieldLeadNote empresaId={empresaId} />
      <NovaVendaSheet
        open={saleOpen}
        onOpenChange={setSaleOpen}
        empresaId={empresaId}
        origin="field"
        defaultProductCode={products[0]}
        onCreated={(leadId) => {
          setSaleOpen(false);
          setLastSale({ leadId, at: Date.now() });
          void refresh();
          navigate(venderLeadHref(leadId, "venda"));
        }}
      />
    </div>
  );
}
