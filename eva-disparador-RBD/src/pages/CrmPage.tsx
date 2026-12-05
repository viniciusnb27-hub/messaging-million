import { useCallback, useDeferredValue, useEffect, useMemo, useRef, useState } from "react";
import { useSearchParams } from "react-router-dom";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { LayoutGrid, List, ListChecks, Plus, Search, Settings2, UsersRound, X } from "lucide-react";
import { ActivityTemplatesDialog } from "@/components/crm/ActivityTemplatesDialog";
import { supabase } from "@/integrations/supabase/client";
import { useUserRole } from "@/hooks/useUserRole";
import { isExecutiveRole } from "@/lib/eva/c-level-spaces";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { PageHeader } from "@/components/eva";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { CrmConfigDialog } from "@/components/crm/CrmConfigDialog";
import { LeadSheet } from "@/components/crm/LeadSheet";
import { CrmLeadList, type CrmListRow } from "@/components/crm/CrmLeadList";
import { CrmBoard, type BoardGroup, type BoardLead } from "@/components/crm/CrmBoard";
import { FunnelPanelView } from "@/components/crm/FunnelPanelView";
import { FunnelQuickFilters } from "@/components/crm/FunnelQuickFilters";
import { Funnel13Control } from "@/components/crm/Funnel13Control";
import { HumanQueue } from "@/components/crm/HumanQueue";
import { LeadFunnelPanel } from "@/components/crm/LeadFunnelPanel";
import { NovaVendaButton } from "@/components/eva/NovaVendaDialog";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  applyQuickFilters,
  buildHumanQueue,
  effectiveLeadValue,
  COMMERCIAL_PIPELINE_NAME,
  EMPTY_QUICK_FILTERS,
  FUNNEL_PHASES_FLAG,
  fetchLeadProfiles,
  groupStagesByPhase,
  phaseOfStage,
  type LeadProfile,
  type QuickFilters,
} from "@/lib/eva/funnel-phases";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import { useFranquiaTelasUnificadas } from "@/hooks/useFranquiaTelasUnificadas";
import { useNomesDeCadastro } from "@/lib/eva/lead-display-name";
import { FunilSupervisorBar } from "@/components/crm/FunilSupervisorBar";
import {
  FLAG_FUNIL_POR_PAPEL,
  chaveDaEtapa,
  etapaDeDestinoDoArraste,
  leadsPorColunaVendedor,
  montarColunasVendedor,
  semRespostaDoVendedor,
  type FunilPapel,
} from "@/lib/eva/funil-por-papel";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import { useAuthStore } from "@/stores/authStore";
import { CrmRevenueStrip } from "@/components/crm/CrmRevenueStrip";
import { CrmChangesFeed } from "@/components/crm/CrmChangesFeed";
import { CrmFilterSheet } from "@/components/crm/CrmFilterSheet";
import { useCrmLeadMeta } from "@/components/crm/use-crm-lead-meta";
import { EMPTY_CRM_FILTERS, getCrmLeadBusinessUnits, searchCrmLeads } from "@/components/crm/data";
import {
  type CrmLeadFilters,
  type CrmLeadBusinessUnit,
  type CrmViewMode,
  type Lead,
  type Pipeline,
  type PipelineSeller,
  type Seller,
  type Stage,
} from "@/components/crm/types";
import { toast } from "sonner";
import { describeRpcError } from "@/lib/eva/conversation-errors";
import { ToggleGroup, ToggleGroupItem } from "@/components/ui/toggle-group";
import { FunnelActionDialog, type FunnelActionRequest } from "@/components/crm/FunnelActionDialog";
import {
  DIRETORIA_CANCEL_UNAVAILABLE,
  describeDiretoriaCancelResult,
  describeFunnelError,
  describeFunnelResult,
  funnelDropDecision,
  groupStagesByBlock,
  isFunnelPipeline,
  reconcileFunnel,
  runDiretoriaCancel,
  runFunnelAction,
  type DiretoriaFineDecision,
} from "@/lib/eva/funil-mobimedical";
import {
  EMPTY_LEAD_OWNERSHIP_FILTERS,
  matchesLeadOwnershipFilters,
  type LeadOwnershipFilters,
} from "@/lib/eva/lead-ownership";
import { distinctLeadOwners } from "@/components/eva/LeadOwnershipPortfolio";
import { CLIENT_STATUS_LABEL } from "@/components/eva/ds/client-status";
import { fetchCockpitSnapshot } from "@/lib/eva/cockpit";
import { fetchCrmRealStatuses, reconcileAutomaticStages } from "@/lib/eva/crm-status-real";
import {
  displayStageName,
  fetchFunnelSummary,
  matchesPeriod,
  productLabel,
  responsibleLabel,
  stageTotals,
  type PeriodKey,
  type StageTotal,
} from "@/lib/eva/crm-receita";

const CRM_LEADS_PAGE_SIZE = 1_000;
const REALTIME_REFRESH_MS = 3_000;
const RECENT_MOVE_MS = 6_000;

type CrmProductOption = { id: string; code: string; name: string };
const ALL_PIPELINES_ID = "__all_pipelines__";

export default function CrmPage() {
  const { isAdmin, isCLevel, role, roles } = useUserRole();
  // Diretoria (admin ou c_level) configura o CRM e cria lead; vendedor e supervisor seguem sem isso.
  const isExecutive = isExecutiveRole(role) || isCLevel;
  const authUserId = useAuthStore((state) => state.user?.id);
  const queryClient = useQueryClient();
  const [searchParams, setSearchParams] = useSearchParams();
  const [pipelines, setPipelines] = useState<Pipeline[]>([]);
  const [products, setProducts] = useState<CrmProductOption[]>([]);
  const [businessUnits, setBusinessUnits] = useState<CrmLeadBusinessUnit[]>([]);
  const [stages, setStages] = useState<Stage[]>([]);
  const [leads, setLeads] = useState<Lead[]>([]);
  const [memberships, setMemberships] = useState<PipelineSeller[]>([]);
  const [sellers, setSellers] = useState<Seller[]>([]);
  const [selectedId, setSelectedId] = useState("");
  const [selectedLead, setSelectedLead] = useState<Lead | null>(null);
  const [configOpen, setConfigOpen] = useState(false);
  const [activitiesOpen, setActivitiesOpen] = useState(false);
  const [newOpen, setNewOpen] = useState(false);
  const [loading, setLoading] = useState(true);
  const [pipelinesFailed, setPipelinesFailed] = useState(false);
  const [loadingLeads, setLoadingLeads] = useState(false);
  const [loadingMoreLeads, setLoadingMoreLeads] = useState(false);
  const [hasMoreLeads, setHasMoreLeads] = useState(false);
  const [nextLeadCursor, setNextLeadCursor] = useState<{ createdAt: string; id: string } | null>(
    null,
  );
  const [viewMode, setViewMode] = useState<CrmViewMode>("kanban");
  const [funnelRequest, setFunnelRequest] = useState<FunnelActionRequest | null>(null);
  const [funnelBusy, setFunnelBusy] = useState(false);
  const reconciledPipelinesRef = useRef(new Set<string>());
  const [filters, setFilters] = useState<CrmLeadFilters>(EMPTY_CRM_FILTERS);
  const [ownerFilters, setOwnerFilters] = useState<LeadOwnershipFilters>(
    EMPTY_LEAD_OWNERSHIP_FILTERS,
  );
  const [period, setPeriod] = useState<PeriodKey>("all");
  const [selectedIds, setSelectedIds] = useState<Set<string>>(new Set());
  // Funil inteligente (flag eva.crm_funnel_phases, desligada): fases, perfil vivo e fila humana.
  const runtime = useEvaV11Runtime();
  const phasesOn = hasEvaV11Flag(runtime.data, FUNNEL_PHASES_FLAG);
  const [quickFilters, setQuickFilters] = useState<QuickFilters>(EMPTY_QUICK_FILTERS);
  // Funil por papel (flag eva.crm_funil_por_papel, desligada): só muda a visão do quadro.
  const [semResposta, setSemResposta] = useState(false);
  const funilPorPapelOn = hasEvaV11Flag(runtime.data, FLAG_FUNIL_POR_PAPEL);
  const contextoDeTrabalho = getDefaultEvaWorkContext(
    roles,
    role,
    getStoredEvaWorkContext(authUserId),
  );
  const papelFunil: FunilPapel | null =
    funilPorPapelOn && !isCLevel && !isAdmin
      ? contextoDeTrabalho === "seller"
        ? "vendedor"
        : contextoDeTrabalho === "supervisor"
          ? "supervisor"
          : null
      : null;
  const [section, setSection] = useState<"board" | "queue" | "panel">("board");
  const [panelLead, setPanelLead] = useState<Lead | null>(null);
  const [recentMoves, setRecentMoves] = useState<Set<string>>(new Set());
  const [newLead, setNewLead] = useState({
    name: "",
    phone: "",
    value: "",
    sellerId: "",
    conversationId: "",
  });
  const isDraggingRef = useRef(false);
  const pendingRefreshRef = useRef(false);
  const refreshTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const recentTimerRef = useRef<ReturnType<typeof setTimeout> | null>(null);
  const leadsRequestRef = useRef(0);
  const leadsRef = useRef<Lead[]>([]);
  leadsRef.current = leads;
  const deferredSearch = useDeferredValue(filters.search);

  const loadAll = useCallback(
    async (preferredId?: string) => {
      setLoading(true);
      const from = supabase.from.bind(supabase) as unknown as (table: string) => any;
      const [pipelinesResult, stagesResult, membershipsResult, productsResult, unitsResult] =
        await Promise.all([
          supabase.from("pipelines").select("*").is("archived_at", null).order("position"),
          supabase.from("pipeline_stages").select("*").order("position"),
          supabase.from("pipeline_sellers").select("*").order("position"),
          from("eva_products").select("id,code,name").in("code", ["MOBIMEDICAL", "FREEMOBI"]),
          getCrmLeadBusinessUnits().catch((error) => {
            toast.error(
              describeRpcError(
                error instanceof Error ? error : null,
                "Não foi possível carregar as revendas autorizadas.",
              ),
            );
            return [];
          }),
        ]);
      // A failed read must not look like "no pipeline": the seller would be told to ask the
      // Super Admin for access they already have.
      setPipelinesFailed(Boolean(pipelinesResult.error || stagesResult.error));
      const nextPipelines = (pipelinesResult.data as Pipeline[]) ?? [];
      setPipelines(nextPipelines);
      setProducts((productsResult.data ?? []) as CrmProductOption[]);
      setBusinessUnits(unitsResult);
      setFilters((current) => ({
        ...current,
        businessUnitIds: current.businessUnitIds.filter((id) =>
          unitsResult.some((unit) => unit.id === id),
        ),
      }));
      // Etapa arquivada (ex.: COM_VENDEDOR, que virou marca no card) não é coluna.
      setStages(((stagesResult.data as Stage[]) ?? []).filter((stage) => !stage.archived_at));
      setMemberships((membershipsResult.data as PipelineSeller[]) ?? []);
      setSelectedId((current) => {
        const desired = preferredId ?? current;
        return nextPipelines.some((pipeline) => pipeline.id === desired)
          ? desired
          : (nextPipelines[0]?.id ?? "");
      });
      // A lista de vendedores vem da Edge admin-create-user (só admin); a Diretoria usa a leitura do próprio perfil.
      if (isAdmin) {
        const { data } = await supabase.functions.invoke("admin-create-user", {
          body: { action: "list-sellers" },
        });
        setSellers((data?.sellers ?? []) as Seller[]);
      } else {
        const {
          data: { user },
        } = await supabase.auth.getUser();
        if (user) {
          const { data } = await supabase
            .from("profiles")
            .select("id, name, email, active")
            .eq("id", user.id)
            .maybeSingle();
          setSellers(data ? [data as Seller] : []);
        }
      }
      setLoading(false);
    },
    [isAdmin],
  );

  const serverFilters = useMemo(
    () => ({
      search: deferredSearch,
      stageId: filters.stageId,
      sellerId: filters.sellerId,
      businessUnitIds: filters.businessUnitIds,
      lifecycleStatus: filters.lifecycleStatus,
      productIds: filters.productIds,
      originSource: filters.originSource,
      attendantType: filters.attendantType,
      portfolioStatus: filters.portfolioStatus,
    }),
    [
      deferredSearch,
      filters.attendantType,
      filters.businessUnitIds,
      filters.lifecycleStatus,
      filters.originSource,
      filters.portfolioStatus,
      filters.productIds,
      filters.sellerId,
      filters.stageId,
    ],
  );

  /**
   * `silent` = recarga do tempo real: não limpa a tela nem mostra o carregando. Só troca o que
   * mudou, para o cartão andar de uma coluna para a outra diante do usuário.
   */
  const loadLeads = useCallback(
    async (silent = false) => {
      const requestId = ++leadsRequestRef.current;
      if (!selectedId) {
        setLeads([]);
        setHasMoreLeads(false);
        setNextLeadCursor(null);
        return;
      }
      if (!silent) {
        setLoadingLeads(true);
        setLoadingMoreLeads(false);
        setHasMoreLeads(false);
        setNextLeadCursor(null);
        setLeads([]);
      }
      try {
        const data = await searchCrmLeads(
          selectedId === ALL_PIPELINES_ID ? null : selectedId,
          serverFilters,
          CRM_LEADS_PAGE_SIZE,
          null,
        );
        if (requestId !== leadsRequestRef.current) return;
        const lastLead = data.at(-1);
        if (!silent) {
          setLeads(data);
          setNextLeadCursor(lastLead ? { createdAt: lastLead.created_at, id: lastLead.id } : null);
          setHasMoreLeads(data.length === CRM_LEADS_PAGE_SIZE);
          return;
        }
        const previous = leadsRef.current;
        const previousStage = new Map(previous.map((lead) => [lead.id, lead.stage_id]));
        const moved = data
          .filter((lead) => {
            const before = previousStage.get(lead.id);
            return before !== undefined && before !== lead.stage_id;
          })
          .map((lead) => lead.id);
        // Páginas mais antigas já carregadas continuam; o resto é o que o banco devolveu agora.
        const keepOlder =
          data.length === CRM_LEADS_PAGE_SIZE && lastLead
            ? previous.filter(
                (lead) =>
                  lead.created_at < lastLead.created_at &&
                  !data.some((item) => item.id === lead.id),
              )
            : [];
        setLeads([...data, ...keepOlder]);
        if (moved.length) {
          setRecentMoves(new Set(moved));
          if (recentTimerRef.current) clearTimeout(recentTimerRef.current);
          recentTimerRef.current = setTimeout(() => setRecentMoves(new Set()), RECENT_MOVE_MS);
        }
      } catch (error) {
        if (requestId === leadsRequestRef.current) {
          if (!silent) {
            setLeads([]);
            setHasMoreLeads(false);
            setNextLeadCursor(null);
            toast.error(
              "Não foi possível carregar os leads agora. Tente de novo em alguns segundos." +
                (error instanceof Error && error.message ? ` Detalhe: ${error.message}` : ""),
            );
          }
        }
      } finally {
        if (requestId === leadsRequestRef.current && !silent) setLoadingLeads(false);
      }
    },
    [selectedId, serverFilters],
  );

  const loadMoreLeads = async () => {
    if (!selectedId || !hasMoreLeads || loadingLeads || loadingMoreLeads) return;

    const requestId = leadsRequestRef.current;
    const cursor = nextLeadCursor;
    if (!cursor) return;
    setLoadingMoreLeads(true);
    try {
      const data = await searchCrmLeads(
        selectedId === ALL_PIPELINES_ID ? null : selectedId,
        serverFilters,
        CRM_LEADS_PAGE_SIZE,
        cursor,
      );
      if (requestId !== leadsRequestRef.current) return;

      setLeads((current) => {
        const currentIds = new Set(current.map((lead) => lead.id));
        return [...current, ...data.filter((lead) => !currentIds.has(lead.id))];
      });
      const lastLead = data.at(-1);
      if (lastLead) setNextLeadCursor({ createdAt: lastLead.created_at, id: lastLead.id });
      setHasMoreLeads(data.length === CRM_LEADS_PAGE_SIZE);
    } catch (error) {
      if (requestId === leadsRequestRef.current) {
        toast.error(
          "Não foi possível carregar mais leads agora. Tente de novo em alguns segundos." +
            (error instanceof Error && error.message ? ` Detalhe: ${error.message}` : ""),
        );
      }
    } finally {
      if (requestId === leadsRequestRef.current) setLoadingMoreLeads(false);
    }
  };

  useEffect(() => {
    loadAll();
  }, [loadAll]);
  // Deep link from Meu Dia / Conversas: /crm?lead=<id>&aba=venda opens that lead's sheet.
  // The read goes through RLS, so a seller only opens leads already visible to them.
  const deepLinkLeadId = searchParams.get("lead");
  useEffect(() => {
    if (!deepLinkLeadId || !/^[0-9a-f-]{36}$/i.test(deepLinkLeadId)) return;
    let active = true;
    void supabase
      .from("crm_leads")
      .select("*")
      .eq("id", deepLinkLeadId)
      .maybeSingle()
      .then(({ data, error }) => {
        if (!active) return;
        if (error || !data) {
          toast.error("Lead não encontrado na sua carteira.");
          return;
        }
        setSelectedLead(data as Lead);
      });
    return () => {
      active = false;
    };
  }, [deepLinkLeadId]);
  useEffect(() => {
    void loadLeads();
  }, [loadLeads]);
  useEffect(() => {
    if (!selectedId) return;
    const channel = supabase
      .channel(`crm-leads-${selectedId}`)
      .on(
        "postgres_changes",
        {
          event: "*",
          schema: "public",
          table: "crm_leads",
          ...(selectedId === ALL_PIPELINES_ID ? {} : { filter: `pipeline_id=eq.${selectedId}` }),
        },
        () => {
          // Defer refresh while user is dragging to avoid cancelling the gesture.
          if (isDraggingRef.current) {
            pendingRefreshRef.current = true;
            return;
          }
          // Com disparo em massa chegam centenas de mudanças por minuto: junta todas
          // numa só recarga (no máximo a cada 3 segundos) para a tela não ficar recarregando.
          if (refreshTimerRef.current) return;
          refreshTimerRef.current = setTimeout(() => {
            refreshTimerRef.current = null;
            if (isDraggingRef.current) {
              pendingRefreshRef.current = true;
              return;
            }
            void loadLeads(true);
            void queryClient.invalidateQueries({ queryKey: ["crm-funil-resumo"] });
          }, REALTIME_REFRESH_MS);
        },
      )
      .subscribe();
    return () => {
      if (refreshTimerRef.current) {
        clearTimeout(refreshTimerRef.current);
        refreshTimerRef.current = null;
      }
      supabase.removeChannel(channel);
    };
  }, [selectedId, loadLeads, queryClient]);
  useEffect(
    () => () => {
      if (recentTimerRef.current) clearTimeout(recentTimerRef.current);
    },
    [],
  );

  const pipelineStages = useMemo(
    () =>
      stages
        .filter((stage) => selectedId === ALL_PIPELINES_ID || stage.pipeline_id === selectedId)
        .sort((a, b) => a.position - b.position),
    [stages, selectedId],
  );
  const sellerMap = useMemo(() => new Map(sellers.map((seller) => [seller.id, seller])), [sellers]);
  const stageMap = useMemo(
    () => new Map(pipelineStages.map((stage) => [stage.id, stage])),
    [pipelineStages],
  );
  const pipelineMap = useMemo(
    () => new Map(pipelines.map((pipeline) => [pipeline.id, pipeline])),
    [pipelines],
  );
  const isSinglePipelineSelected = Boolean(selectedId) && selectedId !== ALL_PIPELINES_ID;

  const funnelMode = isFunnelPipeline(pipelineStages) && isSinglePipelineSelected;
  const phaseMode =
    phasesOn && isSinglePipelineSelected && pipelineStages.some((stage) => phaseOfStage(stage));
  const stageGroups = useMemo<BoardGroup[]>(
    () =>
      phaseMode
        ? groupStagesByPhase(pipelineStages)
        : funnelMode
          ? groupStagesByBlock(pipelineStages)
          : [{ block: null, label: "", stages: pipelineStages }],
    [phaseMode, funnelMode, pipelineStages],
  );
  // Seletor de funil: com a flag ligada só o funil "Comercial MobiMedical" (se ele existir).
  const commercialPipelines = useMemo(
    () => pipelines.filter((pipeline) => COMMERCIAL_PIPELINE_NAME.test(pipeline.name)),
    [pipelines],
  );
  const onlyCommercial = phasesOn && commercialPipelines.length > 0;
  const pipelineOptions = onlyCommercial ? commercialPipelines : pipelines;
  useEffect(() => {
    if (!onlyCommercial || !selectedId || selectedId === ALL_PIPELINES_ID) return;
    if (!commercialPipelines.some((pipeline) => pipeline.id === selectedId)) {
      setSelectedId(commercialPipelines[0].id);
    }
  }, [onlyCommercial, commercialPipelines, selectedId]);

  // Funil MobiMedical: ao abrir, acerta a etapa do que mudou só com o tempo (fim da carência,
  // cortesia ou degustação vencida). Uma vez por pipeline nesta tela; idempotente no banco.
  const funnelEmpresaId = funnelMode ? pipelineStages[0]?.empresa_id : undefined;
  useEffect(() => {
    if (!funnelEmpresaId || reconciledPipelinesRef.current.has(selectedId)) return;
    reconciledPipelinesRef.current.add(selectedId);
    void reconcileFunnel(funnelEmpresaId).then(async ({ data, error }) => {
      const moved = error ? 0 : Number((data as { movidos?: number } | null)?.movidos ?? 0);
      // Avanço pelas etapas livres (flag eva.crm_etapa_automatica; desligada não move nada).
      const advanced = await reconcileAutomaticStages(funnelEmpresaId);
      if (moved + advanced > 0) void loadLeads();
    });
  }, [funnelEmpresaId, loadLeads, selectedId]);

  useEffect(() => {
    if (filters.stageId && !stageMap.has(filters.stageId)) {
      setFilters((current) => ({ ...current, stageId: null }));
    }
  }, [filters.stageId, stageMap]);

  // ── A mesma base para a lista e o quadro ─────────────────────────────────────────────────
  const meta = useCrmLeadMeta(leads);
  const visibleLeads = useMemo(
    () =>
      leads.filter(
        (lead) =>
          matchesPeriod(lead.created_at, period) &&
          matchesLeadOwnershipFilters(
            ownerFilters,
            meta.attributionOf(lead.id),
            meta.statusOf(lead.id),
          ),
      ),
    // attributionsData/statusesData mudam quando os complementos chegam.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [leads, period, ownerFilters, meta.attributionsData, meta.statusesData],
  );
  const funnelCompanyId = pipelineStages[0]?.empresa_id ?? leads[0]?.empresa_id;
  const profilesQuery = useQuery({
    queryKey: [
      "crm-funnel-profiles",
      funnelCompanyId,
      visibleLeads.map((lead) => lead.id).join(","),
    ],
    enabled: phasesOn && Boolean(funnelCompanyId) && visibleLeads.length > 0,
    staleTime: 30_000,
    retry: false,
    queryFn: () =>
      fetchLeadProfiles(
        funnelCompanyId as string,
        visibleLeads.map((lead) => lead.id),
      ),
  });
  const profiles = useMemo(
    () =>
      phasesOn
        ? (profilesQuery.data ?? new Map<string, LeadProfile>())
        : new Map<string, LeadProfile>(),
    [phasesOn, profilesQuery.data],
  );
  const phaseByStage = useMemo(
    () => new Map(pipelineStages.map((stage) => [stage.id, phaseOfStage(stage)])),
    [pipelineStages],
  );
  // Funil por papel: o quadro só muda com funil inteligente, um funil escolhido e etapas por chave.
  const papelAtivo: FunilPapel | null =
    papelFunil && isSinglePipelineSelected && funnelMode && (papelFunil === "vendedor" || phasesOn)
      ? papelFunil
      : null;
  const filteredByQuick = useMemo(
    () =>
      phasesOn
        ? applyQuickFilters(visibleLeads, profiles, phaseByStage, quickFilters)
        : visibleLeads,
    [phasesOn, visibleLeads, profiles, phaseByStage, quickFilters],
  );
  const semRespostaTotal = useMemo(
    () =>
      papelAtivo === "supervisor"
        ? filteredByQuick.filter((lead) =>
            semRespostaDoVendedor(lead, profiles.get(lead.id), stageMap),
          ).length
        : 0,
    [papelAtivo, filteredByQuick, profiles, stageMap],
  );
  const shownLeads = useMemo(
    () =>
      papelAtivo === "supervisor" && semResposta
        ? filteredByQuick.filter((lead) =>
            semRespostaDoVendedor(lead, profiles.get(lead.id), stageMap),
          )
        : filteredByQuick,
    [papelAtivo, semResposta, filteredByQuick, profiles, stageMap],
  );
  const humanQueue = useMemo(
    () => buildHumanQueue(visibleLeads, profiles),
    [visibleLeads, profiles],
  );
  const owners = useMemo(
    () => distinctLeadOwners(leads.map((lead) => ({ attribution: meta.attributionOf(lead.id) }))),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [leads, meta.attributionsData],
  );

  const leadIdsKey = useMemo(() => leads.map((lead) => lead.id).join(","), [leads]);
  const summaryQuery = useQuery({
    queryKey: ["crm-funil-resumo", selectedId, leadIdsKey],
    enabled: isSinglePipelineSelected && !loadingLeads,
    staleTime: 10_000,
    retry: false,
    queryFn: () =>
      fetchFunnelSummary(
        selectedId,
        leads.map((lead) => lead.id),
      ),
  });
  const summary = summaryQuery.data ?? null;
  // Selo do status real no card (só leitura; sem a função no banco, nenhum selo).
  const realStatusQuery = useQuery({
    queryKey: ["crm-status-real", leadIdsKey],
    enabled: leads.length > 0 && !loadingLeads,
    staleTime: 30_000,
    retry: false,
    queryFn: () => fetchCrmRealStatuses(leads.map((lead) => lead.id)),
  });
  const realStatuses = realStatusQuery.data;
  const summaryEmpresaId =
    summary?.scope === "EMPRESA" ? (pipelineStages[0]?.empresa_id ?? null) : null;
  // "Ganho no mês" é o mesmo número do Cockpit (eva_cockpit_snapshot): uma fonte só.
  const cockpitQuery = useQuery({
    queryKey: ["crm-ganho-mes", summaryEmpresaId],
    enabled: Boolean(summaryEmpresaId) && summary?.isFunnel === true,
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchCockpitSnapshot(summaryEmpresaId as string),
  });
  const monthSales = cockpitQuery.data
    ? { cents: cockpitQuery.data.sales.monthCents, count: cockpitQuery.data.salesCount.month }
    : null;

  const statusLabelOf = useCallback(
    (lead: Lead) => {
      const stage = stageMap.get(lead.stage_id);
      if (stage?.funnel_key) return displayStageName(stage.name);
      const status = meta.statusOf(lead.id);
      if (status) return CLIENT_STATUS_LABEL[status];
      return stage ? displayStageName(stage.name) : "Etapa indisponível";
    },
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [stageMap, meta.statusesData],
  );

  // Valor do card: o do lead ou o que o banco calcula pelo contrato/plano (só exibição; a ficha
  // completa e o salvar usam o lead original).
  const franquiaTelas = useFranquiaTelasUnificadas();
  const nomesCadastro = useNomesDeCadastro(
    shownLeads.map((lead) => lead.id),
    franquiaTelas.ativo,
  );
  const valuedLeads = useMemo(() => {
    const base = phasesOn
      ? shownLeads.map((lead) => {
          const value = effectiveLeadValue(lead, profiles.get(lead.id));
          return value === lead.value ? lead : { ...lead, value };
        })
      : shownLeads;
    // Só exibição: o nome de cadastro vence o pushName do WhatsApp (o lead salvo não muda).
    if (!nomesCadastro.size) return base;
    return base.map((lead) => {
      const nome = nomesCadastro.get(lead.id);
      return nome && nome !== lead.contact_name ? { ...lead, contact_name: nome } : lead;
    });
  }, [phasesOn, shownLeads, profiles, nomesCadastro]);
  const boardItems = useMemo(() => {
    const byStage = new Map<string, BoardLead[]>();
    for (const lead of [...valuedLeads].sort((a, b) => a.position - b.position)) {
      const responsible = responsibleLabel(lead, sellerMap);
      const item: BoardLead = {
        lead,
        responsible,
        isEva: !lead.assigned_seller_id,
        product: productLabel(pipelineMap.get(lead.pipeline_id)),
        since: summary?.since.get(lead.id),
        realStatus: realStatuses?.get(lead.id) ?? null,
        ...(phasesOn
          ? {
              stageName: stageMap.get(lead.stage_id)
                ? displayStageName(stageMap.get(lead.stage_id)?.name ?? "")
                : undefined,
              profile: profiles.get(lead.id),
            }
          : {}),
        ...(papelAtivo && chaveDaEtapa(stageMap.get(lead.stage_id) ?? {}) === "AGUARDANDO_PAGAMENTO"
          ? { linkButton: true }
          : {}),
      };
      const list = byStage.get(lead.stage_id);
      if (list) list.push(item);
      else byStage.set(lead.stage_id, [item]);
    }
    return byStage;
  }, [
    valuedLeads,
    sellerMap,
    pipelineMap,
    summary,
    realStatuses,
    phasesOn,
    stageMap,
    profiles,
    papelAtivo,
  ]);
  const totals = useMemo(() => stageTotals(valuedLeads), [valuedLeads]);
  // Visão do vendedor: 5 colunas agrupadas, só os leads dele (cada coluna é um id `col:<id>`).
  const colunasVendedor = useMemo(
    () => (papelAtivo === "vendedor" ? montarColunasVendedor(pipelineStages) : []),
    [papelAtivo, pipelineStages],
  );
  const visaoVendedor = useMemo(() => {
    if (papelAtivo !== "vendedor") return null;
    const porColuna = leadsPorColunaVendedor(
      valuedLeads.map((lead) => ({ lead, profile: profiles.get(lead.id) })),
      stageMap,
      authUserId,
    );
    const items = new Map<string, BoardLead[]>();
    const totaisColuna = new Map<string, StageTotal>();
    const groupStages: Stage[] = [];
    colunasVendedor.forEach((montada, index) => {
      const doColuna = new Set((porColuna.get(montada.coluna.id) ?? []).map((i) => i.lead.id));
      const cartoes: BoardLead[] = [];
      for (const stageId of montada.stageIds) {
        for (const cartao of boardItems.get(stageId) ?? []) {
          if (doColuna.has(cartao.lead.id)) cartoes.push(cartao);
        }
      }
      items.set(montada.boardId, cartoes);
      totaisColuna.set(montada.boardId, {
        count: cartoes.length,
        value: cartoes.reduce((soma, cartao) => soma + (cartao.lead.value ?? 0), 0),
      });
      groupStages.push({
        id: montada.boardId,
        pipeline_id: selectedId,
        name: montada.coluna.label,
        position: index,
        color: ["blue", "amber", "mint", "slate", "red"][index] ?? "slate",
      });
    });
    return {
      groups: [{ block: null, label: "", stages: groupStages }] as BoardGroup[],
      items,
      totals: totaisColuna,
    };
  }, [
    papelAtivo,
    valuedLeads,
    profiles,
    stageMap,
    authUserId,
    colunasVendedor,
    boardItems,
    selectedId,
  ]);
  const listRows = useMemo<CrmListRow[]>(
    () =>
      valuedLeads.map((lead) => ({
        lead,
        stage: stageMap.get(lead.stage_id),
        statusLabel: statusLabelOf(lead),
        responsible: responsibleLabel(lead, sellerMap),
        isEva: !lead.assigned_seller_id,
        product: productLabel(pipelineMap.get(lead.pipeline_id)),
        since: summary?.since.get(lead.id),
        attribution: meta.attributionOf(lead.id),
      })),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [valuedLeads, stageMap, statusLabelOf, sellerMap, pipelineMap, summary, meta.attributionsData],
  );

  // ── Mudar a etapa: quadro, lista e seleção usam a mesma regra ────────────────────────────
  const flushPending = useCallback(() => {
    if (pendingRefreshRef.current) {
      pendingRefreshRef.current = false;
      void loadLeads(true);
    }
  }, [loadLeads]);

  const changeStage = async (lead: Lead, targetStage: Stage) => {
    if (lead.stage_id === targetStage.id) return flushPending();
    const decision = funnelDropDecision(targetStage, { isDiretoria: isCLevel });
    if (decision.kind === "bloqueada") {
      toast.error(decision.message);
      return flushPending();
    }
    if (decision.kind === "acao") {
      setFunnelRequest({ leadId: lead.id, leadName: lead.contact_name, action: decision.action });
      return flushPending();
    }
    const previous = leadsRef.current;
    const positions = previous
      .filter((item) => item.stage_id === targetStage.id)
      .map((item) => item.position);
    const position = positions.length ? Math.max(...positions) + 1 : 0;
    setLeads((current) =>
      current.map((item) =>
        item.id === lead.id ? { ...item, stage_id: targetStage.id, position } : item,
      ),
    );
    const { error } = await supabase
      .from("crm_leads")
      .update({ stage_id: targetStage.id, position })
      .eq("id", lead.id);
    if (error) {
      setLeads(previous);
      toast.error(
        describeRpcError(error, "Não foi possível mover o lead de etapa. Tente de novo."),
      );
    } else {
      void queryClient.invalidateQueries({ queryKey: ["crm-funil-resumo"] });
    }
    flushPending();
  };

  const handleBoardMove = (leadId: string, stageId: string | null) => {
    isDraggingRef.current = false;
    const lead = leadsRef.current.find((item) => item.id === leadId);
    // Coluna agrupada do vendedor: o lead vai para a 1ª etapa daquela coluna.
    const realStageId =
      stageId && papelAtivo === "vendedor"
        ? etapaDeDestinoDoArraste(stageId, colunasVendedor)
        : stageId;
    const target = realStageId
      ? pipelineStages.find((stage) => stage.id === realStageId)
      : undefined;
    if (!lead || !target) return flushPending();
    void changeStage(lead, target);
  };

  const confirmFunnelAction = async (
    reason: string,
    confirmed: boolean,
    fine?: DiretoriaFineDecision,
  ) => {
    if (!funnelRequest) return;
    setFunnelBusy(true);
    try {
      if (funnelRequest.action === "CANCELADO") {
        // Cancelamento pela Diretoria: RPC da frente Financeiro, ligada por nome.
        const result = await runDiretoriaCancel(funnelRequest.leadId, reason, fine ?? null);
        if (result.unavailable) {
          toast.error(DIRETORIA_CANCEL_UNAVAILABLE);
          setFunnelRequest(null);
          return;
        }
        if (result.error) {
          toast.error(describeFunnelError(result.error));
          return;
        }
        toast.success(describeDiretoriaCancelResult(result.data));
      } else {
        const { data, error } = await runFunnelAction(
          funnelRequest.leadId,
          funnelRequest.action,
          reason,
          confirmed,
        );
        if (error) {
          toast.error(describeFunnelError(error));
          return;
        }
        const outcome = describeFunnelResult(data);
        if (outcome.ok) toast.success(outcome.message);
        else toast.error(outcome.message);
      }
      setFunnelRequest(null);
      await loadLeads(true);
      void queryClient.invalidateQueries({ queryKey: ["crm-funil-resumo"] });
    } finally {
      setFunnelBusy(false);
    }
  };

  // ── Seleção (a mesma na lista e no quadro) ──────────────────────────────────────────────
  const toggleSelect = useCallback((leadId: string) => {
    setSelectedIds((current) => {
      const next = new Set(current);
      if (next.has(leadId)) next.delete(leadId);
      else next.add(leadId);
      return next;
    });
  }, []);
  const toggleAll = useCallback((ids: string[], select: boolean) => {
    setSelectedIds((current) => {
      const next = new Set(current);
      for (const id of ids) {
        if (select) next.add(id);
        else next.delete(id);
      }
      return next;
    });
  }, []);
  // Quem saiu da base (filtro novo, outro funil) sai da seleção.
  useEffect(() => {
    setSelectedIds((current) => {
      if (current.size === 0) return current;
      const present = new Set(shownLeads.map((lead) => lead.id));
      const kept = [...current].filter((id) => present.has(id));
      return kept.length === current.size ? current : new Set(kept);
    });
  }, [shownLeads]);

  const freeStages = pipelineStages.filter(
    (stage) => funnelDropDecision(stage, { isDiretoria: isCLevel }).kind === "livre",
  );
  const moveSelected = async (stageId: string) => {
    const target = stageMap.get(stageId);
    if (!target) return;
    const chosen = leads.filter((lead) => selectedIds.has(lead.id) && lead.stage_id !== target.id);
    if (!chosen.length) return;
    const results = await Promise.all(
      chosen.map((lead) =>
        supabase.from("crm_leads").update({ stage_id: target.id }).eq("id", lead.id),
      ),
    );
    const failed = results.filter((result) => result.error).length;
    if (failed) toast.error(`${failed} de ${chosen.length} contatos não puderam ser movidos.`);
    else toast.success(`${chosen.length} contatos movidos para ${displayStageName(target.name)}.`);
    setSelectedIds(new Set());
    await loadLeads(true);
    void queryClient.invalidateQueries({ queryKey: ["crm-funil-resumo"] });
  };

  const createLead = async (event: React.FormEvent) => {
    event.preventDefault();
    if (!isSinglePipelineSelected) return toast.error("Selecione um pipeline para criar um lead");
    const firstStage = pipelineStages[0];
    if (!firstStage) return toast.error("Crie uma etapa antes de adicionar leads");
    const payload = {
      pipeline_id: selectedId,
      stage_id: firstStage.id,
      contact_name: newLead.name.trim(),
      contact_number: newLead.phone.trim(),
      value: newLead.value ? Number(newLead.value) : null,
      assigned_seller_id: newLead.sellerId || null,
      conversation_id: newLead.conversationId.trim() || null,
      position: leads.filter((lead) => lead.stage_id === firstStage.id).length,
    };
    const { error } = await supabase.from("crm_leads").insert(payload);
    if (error)
      return toast.error(
        describeRpcError(error, "Não foi possível criar o lead. Confira os dados."),
      );
    setNewOpen(false);
    setNewLead({ name: "", phone: "", value: "", sellerId: "", conversationId: "" });
    await loadLeads();
    toast.success("Lead adicionado");
  };

  // ── Filtros ─────────────────────────────────────────────────────────────────────────────
  const activeFilterCount = [
    filters.stageId,
    filters.sellerId,
    filters.productIds.length > 0,
    filters.businessUnitIds.length > 0,
    filters.attendantType,
    filters.portfolioStatus,
    filters.lifecycleStatus !== EMPTY_CRM_FILTERS.lifecycleStatus,
    ownerFilters.channel,
    ownerFilters.ownerKind || ownerFilters.ownerId,
    period !== "all",
  ].filter(Boolean).length;
  const clearFilters = () => {
    setFilters((current) => ({ ...EMPTY_CRM_FILTERS, search: current.search }));
    setOwnerFilters(EMPTY_LEAD_OWNERSHIP_FILTERS);
    setPeriod("all");
  };
  const filterSellers = memberships
    .filter((item) => selectedId === ALL_PIPELINES_ID || item.pipeline_id === selectedId)
    .map((item) => sellerMap.get(item.seller_id))
    .filter((seller): seller is Seller => Boolean(seller))
    .map((seller) => ({ id: seller.id, label: seller.name || seller.email || "Vendedor" }));
  const effectiveView: CrmViewMode = isSinglePipelineSelected ? viewMode : "list";
  const showSummary = isSinglePipelineSelected && summary?.isFunnel === true;
  const openLead = (lead: Lead) => {
    const original = leads.find((item) => item.id === lead.id) ?? lead;
    if (phasesOn) setPanelLead(original);
    else setSelectedLead(original);
  };
  // Faixa "Em negociação": com o funil por fases, soma o valor de exibição dos contatos nas fases de venda.
  const stripSummary =
    summary && phasesOn && profiles.size > 0
      ? {
          ...summary,
          negotiation: {
            ...summary.negotiation,
            value: Math.max(
              summary.negotiation.value,
              valuedLeads
                .filter((lead) => {
                  const phase = phaseByStage.get(lead.stage_id);
                  return phase === "atrair" || phase === "experimentar" || phase === "converter";
                })
                .reduce((sum, lead) => sum + (lead.value ?? 0), 0),
            ),
          },
        }
      : summary;
  const openLeadById = (leadId: string) => {
    const found = leads.find((lead) => lead.id === leadId);
    if (found) openLead(found);
  };

  return (
    <div className="flex min-h-[calc(100vh-8rem)] flex-col gap-4">
      <PageHeader
        eyebrow="Comercial"
        title="CRM"
        actions={
          <>
            <Select
              value={selectedId}
              onValueChange={(value) => {
                setSelectedId(value);
                if (value === ALL_PIPELINES_ID) setViewMode("list");
              }}
            >
              <SelectTrigger className="min-w-56" aria-label="Funil">
                <SelectValue placeholder="Selecione um funil" />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value={ALL_PIPELINES_ID}>Todos os funis</SelectItem>
                {pipelineOptions.map((pipeline) => (
                  <SelectItem key={pipeline.id} value={pipeline.id}>
                    {pipeline.name}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
            <NovaVendaButton />
            {isExecutive && (
              <>
                <Button variant="outline" onClick={() => setActivitiesOpen(true)}>
                  <ListChecks className="mr-2 h-4 w-4" />
                  Gestão de Atividades
                </Button>
                <Button
                  variant="outline"
                  onClick={() => setConfigOpen(true)}
                  disabled={!isSinglePipelineSelected}
                >
                  <Settings2 className="mr-2 h-4 w-4" />
                  Configurar
                </Button>
                <Button onClick={() => setNewOpen(true)} disabled={!isSinglePipelineSelected}>
                  <Plus className="mr-2 h-4 w-4" />
                  Novo lead
                </Button>
              </>
            )}
          </>
        }
      />

      {showSummary && summary ? (
        <>
          <CrmRevenueStrip
            summary={stripSummary ?? summary}
            loading={summaryQuery.isFetching && !summaryQuery.data}
            monthSales={monthSales}
          />
          <CrmChangesFeed
            total={summary.today.total}
            items={summary.today.items}
            onOpenLead={openLeadById}
          />
        </>
      ) : null}

      {pipelines.length ? (
        <div className="flex flex-wrap items-center gap-2" data-testid="crm-barra">
          <div className="relative min-w-0 flex-1 basis-56">
            <Search className="absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" />
            <Input
              id="crm-search"
              value={filters.search}
              onChange={(event) =>
                setFilters((current) => ({ ...current, search: event.target.value }))
              }
              className="pl-9"
              placeholder="Buscar por nome, telefone ou e-mail"
              aria-label="Buscar"
            />
          </div>
          <CrmFilterSheet
            filters={filters}
            onFiltersChange={setFilters}
            onProductsChange={(productIds) => {
              setFilters((current) => ({ ...current, productIds }));
              setSelectedId(ALL_PIPELINES_ID);
              setViewMode("list");
            }}
            ownerFilters={ownerFilters}
            onOwnerFiltersChange={setOwnerFilters}
            period={period}
            onPeriodChange={setPeriod}
            products={products}
            businessUnits={businessUnits}
            stages={pipelineStages}
            sellers={filterSellers}
            owners={owners}
            showFinance={isAdmin || isCLevel || role === "franchise_manager"}
            activeCount={activeFilterCount}
            onClear={clearFilters}
          />
          <ToggleGroup
            type="single"
            value={effectiveView}
            onValueChange={(value) => value && setViewMode(value as CrmViewMode)}
            variant="outline"
            aria-label="Modo de visualização"
          >
            <ToggleGroupItem
              value="kanban"
              aria-label="Quadro"
              disabled={!isSinglePipelineSelected}
            >
              <LayoutGrid className="mr-2 h-4 w-4" />
              Quadro
            </ToggleGroupItem>
            <ToggleGroupItem value="list" aria-label="Lista">
              <List className="mr-2 h-4 w-4" />
              Lista
            </ToggleGroupItem>
          </ToggleGroup>
        </div>
      ) : null}

      {isCLevel && isSinglePipelineSelected ? (
        <Funnel13Control
          empresaId={funnelCompanyId}
          pipelineId={selectedId}
          onChanged={() => void loadAll(selectedId)}
        />
      ) : null}

      {phasesOn && isSinglePipelineSelected && pipelineStages.length > 0 ? (
        <div className="space-y-3" data-testid="crm-funil-inteligente">
          <ToggleGroup
            type="single"
            value={section}
            onValueChange={(value) => value && setSection(value as typeof section)}
            variant="outline"
            aria-label="Seção do funil"
            className="justify-start"
          >
            <ToggleGroupItem value="board" aria-label="Funil" className="min-h-11 sm:min-h-9">
              Funil
            </ToggleGroupItem>
            <ToggleGroupItem
              value="queue"
              aria-label="Precisa de você"
              className="min-h-11 sm:min-h-9"
              data-testid="aba-precisa-de-voce"
            >
              Precisa de você
              {humanQueue.length > 0 ? (
                <span className="ml-2 rounded-full bg-destructive px-1.5 text-[11px] font-semibold text-destructive-foreground">
                  {humanQueue.length}
                </span>
              ) : null}
            </ToggleGroupItem>
            {isCLevel || isAdmin ? (
              <ToggleGroupItem
                value="panel"
                aria-label="Painel do funil"
                className="min-h-11 sm:min-h-9"
                data-testid="aba-painel-funil"
              >
                Painel do funil
              </ToggleGroupItem>
            ) : null}
          </ToggleGroup>
          {section === "board" ? (
            <FunnelQuickFilters value={quickFilters} onChange={setQuickFilters} />
          ) : null}
          {section === "board" && papelAtivo === "supervisor" ? (
            <FunilSupervisorBar
              empresaId={funnelCompanyId}
              sellerId={filters.sellerId || null}
              onSellerChange={(sellerId) =>
                setFilters((current) => ({ ...current, sellerId: sellerId ?? "" }))
              }
              semResposta={semResposta}
              semRespostaTotal={semRespostaTotal}
              onToggleSemResposta={() => setSemResposta((current) => !current)}
            />
          ) : null}
        </div>
      ) : null}

      {selectedIds.size > 0 ? (
        <div
          className="flex flex-wrap items-center gap-2 rounded-lg border border-primary/40 bg-primary/5 px-3 py-2 text-sm"
          data-testid="crm-selecao"
        >
          <span className="font-medium">
            {selectedIds.size} {selectedIds.size === 1 ? "selecionado" : "selecionados"}
          </span>
          {freeStages.length > 0 ? (
            <Select value="" onValueChange={(value) => void moveSelected(value)}>
              <SelectTrigger className="h-8 w-48" aria-label="Mover selecionados para">
                <SelectValue placeholder="Mover para…" />
              </SelectTrigger>
              <SelectContent>
                {freeStages.map((stage) => (
                  <SelectItem key={stage.id} value={stage.id}>
                    {displayStageName(stage.name)}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          ) : null}
          <Button
            type="button"
            variant="ghost"
            size="sm"
            className="ml-auto h-8"
            onClick={() => setSelectedIds(new Set())}
          >
            <X className="mr-1 h-3.5 w-3.5" />
            Limpar seleção
          </Button>
        </div>
      ) : null}

      {loading || loadingLeads ? (
        <div className="flex flex-1 items-center justify-center">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </div>
      ) : pipelinesFailed ? (
        <div className="flex flex-1 flex-col items-center justify-center rounded-lg border border-dashed p-10 text-center">
          <UsersRound className="mb-3 h-10 w-10 text-muted-foreground" />
          <h2 className="font-semibold">Não foi possível carregar os funis</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Verifique a internet e tente de novo. Seus leads não foram alterados.
          </p>
          <Button className="mt-4" onClick={() => void loadAll()}>
            Tentar novamente
          </Button>
        </div>
      ) : pipelines.length === 0 ? (
        <div className="flex flex-1 flex-col items-center justify-center rounded-lg border border-dashed p-10 text-center">
          <UsersRound className="mb-3 h-10 w-10 text-muted-foreground" />
          <h2 className="font-semibold">Nenhum funil disponível</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            {isExecutive
              ? "Crie seu primeiro funil para começar."
              : "Peça a um administrador para adicionar você a um funil."}
          </p>
          {isExecutive && (
            <Button className="mt-4" onClick={() => setConfigOpen(true)}>
              Configurar CRM
            </Button>
          )}
        </div>
      ) : pipelineStages.length === 0 ? (
        <div className="flex flex-1 items-center justify-center rounded-lg border border-dashed text-sm text-muted-foreground">
          Este funil ainda não possui etapas.
        </div>
      ) : phasesOn && section === "queue" ? (
        <HumanQueue
          items={humanQueue}
          onOpen={(leadId) => {
            const found = leads.find((lead) => lead.id === leadId);
            if (found) setPanelLead(found);
          }}
        />
      ) : phasesOn && section === "panel" && (isCLevel || isAdmin) ? (
        <FunnelPanelView empresaId={funnelCompanyId} />
      ) : effectiveView === "list" ? (
        <CrmLeadList
          rows={listRows}
          stages={pipelineStages}
          selectedIds={selectedIds}
          onToggleSelect={toggleSelect}
          onToggleAll={toggleAll}
          onLeadClick={openLead}
          onChangeStage={(lead, stage) => void changeStage(lead, stage)}
        />
      ) : (
        <CrmBoard
          groups={visaoVendedor ? visaoVendedor.groups : stageGroups}
          funnelMode={visaoVendedor ? false : funnelMode || Boolean(phaseMode)}
          itemsByStage={visaoVendedor ? visaoVendedor.items : boardItems}
          totals={visaoVendedor ? visaoVendedor.totals : totals}
          selectedIds={selectedIds}
          recentMoves={recentMoves}
          onToggleSelect={toggleSelect}
          onLeadClick={openLead}
          onMove={handleBoardMove}
          onDraggingChange={(dragging) => {
            isDraggingRef.current = dragging;
          }}
        />
      )}

      {hasMoreLeads && !loadingLeads && (
        <div className="flex items-center justify-center gap-3 py-3">
          <span className="text-sm text-muted-foreground">{leads.length} leads carregados</span>
          <Button variant="outline" onClick={loadMoreLeads} disabled={loadingMoreLeads}>
            {loadingMoreLeads ? "Carregando…" : "Carregar mais leads"}
          </Button>
        </div>
      )}

      <FunnelActionDialog
        request={funnelRequest}
        busy={funnelBusy}
        empresaId={funnelEmpresaId}
        onCancel={() => setFunnelRequest(null)}
        onConfirm={confirmFunnelAction}
      />

      {phasesOn ? (
        <LeadFunnelPanel
          lead={panelLead}
          stageName={
            panelLead && stageMap.get(panelLead.stage_id)
              ? displayStageName(stageMap.get(panelLead.stage_id)?.name ?? "")
              : "Etapa indisponível"
          }
          phase={panelLead ? (phaseByStage.get(panelLead.stage_id) ?? null) : null}
          profile={panelLead ? profiles.get(panelLead.id) : undefined}
          onClose={() => setPanelLead(null)}
          onOpenFull={(lead) => {
            setPanelLead(null);
            setSelectedLead(lead);
          }}
          onChanged={() => {
            void queryClient.invalidateQueries({ queryKey: ["crm-funnel-profiles"] });
            void queryClient.invalidateQueries({ queryKey: ["crm-funnel-history"] });
            void loadLeads(true);
          }}
        />
      ) : null}

      <LeadSheet
        lead={selectedLead}
        stages={pipelineStages}
        initialTab={
          selectedLead && selectedLead.id === deepLinkLeadId && searchParams.get("aba") === "venda"
            ? "sale"
            : "details"
        }
        onClose={() => {
          setSelectedLead(null);
          if (deepLinkLeadId) setSearchParams({}, { replace: true });
        }}
        onSaved={(lead) => {
          setLeads((current) => current.map((item) => (item.id === lead.id ? lead : item)));
          setSelectedLead(lead);
          void queryClient.invalidateQueries({ queryKey: ["crm-funil-resumo"] });
        }}
      />
      {isExecutive && (
        <>
          <CrmConfigDialog
            open={configOpen}
            pipelines={pipelines}
            selectedId={selectedId}
            stages={stages}
            memberships={memberships}
            onOpenChange={setConfigOpen}
            onRefresh={loadAll}
          />
          <ActivityTemplatesDialog open={activitiesOpen} onOpenChange={setActivitiesOpen} />
        </>
      )}
      <Dialog open={newOpen} onOpenChange={setNewOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Novo lead</DialogTitle>
            <DialogDescription>
              Adicione um contato ao início deste funil. Sem vendedor definido, a distribuição
              automática escolhe quem atende.
            </DialogDescription>
          </DialogHeader>
          <form className="space-y-4" onSubmit={createLead}>
            <div className="space-y-2">
              <Label>Nome</Label>
              <Input
                value={newLead.name}
                onChange={(e) => setNewLead({ ...newLead, name: e.target.value })}
                required
              />
            </div>
            <div className="space-y-2">
              <Label>Número</Label>
              <Input
                value={newLead.phone}
                onChange={(e) => setNewLead({ ...newLead, phone: e.target.value })}
                required
              />
            </div>
            <div className="space-y-2">
              <Label>Valor</Label>
              <Input
                type="number"
                min="0"
                step="0.01"
                value={newLead.value}
                onChange={(e) => setNewLead({ ...newLead, value: e.target.value })}
              />
            </div>
            <div className="space-y-2">
              <Label>Vendedor</Label>
              <Select
                value={newLead.sellerId || "round-robin"}
                onValueChange={(value) =>
                  setNewLead({ ...newLead, sellerId: value === "round-robin" ? "" : value })
                }
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="round-robin">Distribuição automática</SelectItem>
                  {memberships
                    .filter((item) => item.pipeline_id === selectedId)
                    .map((item) => sellerMap.get(item.seller_id))
                    .filter((seller): seller is Seller => Boolean(seller))
                    .map((seller) => (
                      <SelectItem key={seller.id} value={seller.id}>
                        {seller.name || seller.email}
                      </SelectItem>
                    ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>ID da conversa (opcional)</Label>
              <Input
                value={newLead.conversationId}
                onChange={(e) => setNewLead({ ...newLead, conversationId: e.target.value })}
                placeholder="UUID da conversa existente"
              />
            </div>
            <DialogFooter>
              <Button type="button" variant="outline" onClick={() => setNewOpen(false)}>
                Cancelar
              </Button>
              <Button type="submit">Adicionar lead</Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}
