import { useCallback, useEffect, useState } from "react";
import { Link, useParams, useSearchParams } from "react-router-dom";
import { ArrowLeft } from "lucide-react";
import { EmptyState, ErrorState } from "@/components/eva";
import {
  LeadCockpit,
  LeadContactActions,
  type CockpitLead,
} from "@/components/eva/vender/LeadCockpit";
import { Skeleton } from "@/components/ui/skeleton";
import { useOpenLeads } from "@/lib/eva/vender/open-leads";
import { supabase } from "@/integrations/supabase/client";
import {
  COCKPIT_TABS,
  VENDER_PRODUCT_CODES,
  VENDER_ROUTES,
  type CockpitTab,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";

const UUID_PATTERN = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

type LoadedLead = CockpitLead & { empresaId: string };
type LoadState =
  | { status: "loading" }
  | { status: "missing" }
  | { status: "error" }
  | { status: "ready"; lead: LoadedLead };

function asProductCode(value: unknown): VenderProductCode | null {
  return typeof value === "string" && (VENDER_PRODUCT_CODES as readonly string[]).includes(value)
    ? (value as VenderProductCode)
    : null;
}

/** Carrega o lead de `crm_leads` sob RLS: o vendedor só abre lead que já é da carteira dele. */
function useLead(leadId: string | undefined) {
  const [state, setState] = useState<LoadState>({ status: "loading" });
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    if (!leadId || !UUID_PATTERN.test(leadId)) {
      setState({ status: "missing" });
      return;
    }
    let cancelled = false;
    setState({ status: "loading" });
    void (async () => {
      const { data, error } = await supabase
        .from("crm_leads")
        .select("id, empresa_id, pipeline_id, conversation_id, contact_name, contact_number")
        .eq("id", leadId)
        .maybeSingle();
      if (cancelled) return;
      if (error) {
        setState({ status: "error" });
        return;
      }
      if (!data) {
        setState({ status: "missing" });
        return;
      }
      // O produto do lead é o do funil dele; sem funil legível, a aba Venda deixa escolher.
      const { data: pipeline } = await supabase
        .from("pipelines")
        .select("product_key")
        .eq("id", data.pipeline_id)
        .maybeSingle();
      if (cancelled) return;
      const productCode = asProductCode(
        (pipeline as { product_key?: unknown } | null)?.product_key,
      );
      setState({
        status: "ready",
        lead: {
          id: data.id,
          empresaId: data.empresa_id,
          contactName: data.contact_name,
          contactNumber: data.contact_number,
          conversationId: data.conversation_id,
          productCode,
        },
      });
    })();
    return () => {
      cancelled = true;
    };
  }, [attempt, leadId]);

  const retry = useCallback(() => setAttempt((current) => current + 1), []);
  return { state, retry };
}

export default function VenderLeadV11Page() {
  const { leadId } = useParams();
  const [searchParams, setSearchParams] = useSearchParams();
  const { state, retry } = useLead(leadId);
  const { pin } = useOpenLeads();

  const requestedTab = searchParams.get("aba");
  const tab: CockpitTab = (COCKPIT_TABS as readonly string[]).includes(requestedTab ?? "")
    ? (requestedTab as CockpitTab)
    : "conversa";

  const onTabChange = useCallback(
    (next: CockpitTab) => {
      setSearchParams(
        (current) => {
          const params = new URLSearchParams(current);
          params.set("aba", next);
          return params;
        },
        { replace: true },
      );
    },
    [setSearchParams],
  );

  const readyLead = state.status === "ready" ? state.lead : null;
  useEffect(() => {
    if (!readyLead) return;
    pin({
      leadId: readyLead.id,
      name: readyLead.contactName,
      productCode: readyLead.productCode,
      openedAt: new Date().toISOString(),
    });
  }, [readyLead, pin]);

  if (state.status === "loading") {
    return (
      <div className="space-y-3" role="status" aria-label="Carregando o atendimento">
        <Skeleton className="h-8 w-1/3" />
        <Skeleton className="h-[28rem] w-full" />
      </div>
    );
  }

  if (state.status === "error") {
    return (
      <ErrorState
        title="Não foi possível abrir o atendimento"
        description="Confira a internet e tente novamente."
        actions={[{ label: "Tentar novamente", onClick: retry }]}
      />
    );
  }

  if (state.status === "missing") {
    return (
      <EmptyState
        title="Atendimento não encontrado"
        description="Este cliente não está na sua carteira. Volte para o Hoje e escolha outro atendimento."
        action={
          <Link
            to={VENDER_ROUTES.home}
            className="inline-flex min-h-11 items-center gap-1 text-sm font-medium text-eva-v-action underline-offset-4 hover:underline"
          >
            <ArrowLeft className="h-4 w-4" aria-hidden="true" />
            Voltar para o Hoje
          </Link>
        }
      />
    );
  }

  return (
    <div className="flex h-full min-h-0 flex-col gap-2">
      <div className="flex shrink-0 min-w-0 items-center gap-2">
        <Link
          to={VENDER_ROUTES.home}
          aria-label="Voltar para o Hoje"
          className="inline-flex size-11 shrink-0 items-center justify-center rounded-md text-muted-foreground hover:bg-eva-v-action-soft focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-eva-v-action focus-visible:ring-offset-2 focus-visible:ring-offset-eva-v-surface"
        >
          <ArrowLeft className="h-5 w-5" aria-hidden="true" />
        </Link>
        {/* No desktop o nome já está no título da casca; no celular a faixa dela some. */}
        <h1 className="min-w-0 flex-1 truncate text-lg font-semibold lg:sr-only">
          {state.lead.contactName}
        </h1>
        <LeadContactActions
          name={state.lead.contactName}
          number={state.lead.contactNumber}
          hasConversation={Boolean(state.lead.conversationId)}
          onWhatsapp={() => onTabChange("conversa")}
        />
      </div>
      <div className="min-h-0 flex-1">
        <LeadCockpit
          empresaId={state.lead.empresaId}
          lead={state.lead}
          tab={tab}
          onTabChange={onTabChange}
        />
      </div>
    </div>
  );
}
