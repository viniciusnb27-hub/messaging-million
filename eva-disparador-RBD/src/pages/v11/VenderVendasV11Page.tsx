import { useMemo, useState } from "react";
import { ArrowUpRight, Search } from "lucide-react";
import { Link } from "react-router-dom";
import { useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { StatusBadge } from "@/components/eva";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { rawRpc } from "@/integrations/supabase/rpc";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import type { EvaSellerWorkspaceSummary } from "@/lib/eva/v11/read-models";
import { formatPercent } from "@/lib/eva/v11/format";
import { formatCents } from "@/lib/eva/seller-sale";
import {
  listMyProposals,
  proposalStatusLabel,
  type ProposalStatus,
  type SellerProposal,
} from "@/lib/eva/seller-proposal-client";
import {
  COMMISSION_NOT_A_SELLER,
  fetchSellerCommissionPreview,
} from "@/lib/eva/seller-commission-client";
import { fetchFranchiseCommission, fetchTeamRanking } from "@/lib/eva/seller-tools-client";
import {
  VENDER_PRODUCT_CODES,
  VENDER_PRODUCT_LABEL,
  venderLeadHref,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";
import { useAuthStore } from "@/stores/authStore";

export const COMMISSION_UNDEFINED_TEXT = "Comissão deste produto ainda não definida pela Diretoria";

export type VendasFilters = {
  query: string;
  status: ProposalStatus | "";
  product: VenderProductCode | "";
};
export const EMPTY_VENDAS_FILTERS: VendasFilters = { query: "", status: "", product: "" };

/** A lista `eva_seller_my_proposals` hoje é toda do MobiMedical; os outros produtos entram com o adaptador. */
export const proposalProduct = (_proposal: SellerProposal): VenderProductCode => "MOBIMEDICAL";

const STATUS_FILTER_LABEL: Record<ProposalStatus, string> = {
  DRAFT: "Rascunho",
  SENT: "Enviada",
  ACCEPTED: "Aceita",
  CONFIRMED: "Paga / ativa",
  EXPIRED: "Vencida",
  CANCELLED: "Cancelada",
};

export function filterProposals(items: readonly SellerProposal[], filters: VendasFilters) {
  const needle = filters.query.trim().toLocaleLowerCase("pt-BR");
  return items.filter((item) => {
    if (filters.status && item.status !== filters.status) return false;
    if (filters.product && proposalProduct(item) !== filters.product) return false;
    if (!needle) return true;
    return [item.contactName ?? "", item.companyLegalName ?? ""].some((value) =>
      value.toLocaleLowerCase("pt-BR").includes(needle),
    );
  });
}

function proposalTone(status: ProposalStatus) {
  if (status === "CONFIRMED") return "success" as const;
  if (status === "CANCELLED" || status === "EXPIRED") return "neutral" as const;
  return "info" as const;
}

/** Lista de propostas: tabela no desktop, cartões no celular. Recebe os dados prontos. */
export function ProposalList({ items }: { items: readonly SellerProposal[] }) {
  return (
    <ul className="divide-y divide-border/70 overflow-hidden rounded-[1.35rem] border border-eva-v-border">
      {items.map((item) => (
        <li
          key={item.proposalId}
          className="grid gap-2 px-4 py-3 md:grid-cols-[minmax(0,1fr)_auto_auto] md:items-center"
        >
          <div className="min-w-0">
            <p className="truncate font-medium">
              {item.contactName ?? "Cliente"}
              {item.customerKind === "COMPANY" && item.companyLegalName
                ? ` · ${item.companyLegalName}`
                : ""}
            </p>
            <p className="text-xs text-muted-foreground">
              {VENDER_PRODUCT_LABEL[proposalProduct(item)]} ·{" "}
              {item.customerKind === "COMPANY" ? `${item.lives} vidas` : "Pessoa física"} ·{" "}
              {formatCents(item.monthlyAmountCents)}/mês ·{" "}
              {item.billingMode === "POSTPAID" ? "fatura mensal" : "PIX"}
            </p>
          </div>
          <StatusBadge tone={proposalTone(item.status)}>{proposalStatusLabel(item)}</StatusBadge>
          <Button asChild variant="ghost" className="min-h-11 justify-start md:justify-center">
            <Link to={venderLeadHref(item.leadId, "venda")}>
              Abrir venda
              <ArrowUpRight className="ml-2 size-4" aria-hidden="true" />
            </Link>
          </Button>
        </li>
      ))}
    </ul>
  );
}

/** Política publicada: `null` = sem política (mostra o aviso padrão). Formato tolerante. */
export function readProductPolicyText(data: unknown): string | null {
  if (!data || typeof data !== "object") return null;
  const raw = data as Record<string, unknown>;
  if (raw.enabled === false || raw.published === false) return null;
  const policy = (raw.policy ?? raw) as Record<string, unknown>;
  if (typeof policy.label === "string" && policy.label) return policy.label;
  if (typeof policy.sellerRateBps === "number" && policy.sellerRateBps > 0) {
    const rate = String(policy.sellerRateBps / 100).replace(".", ",");
    const parcelas =
      typeof policy.sellerInstallments === "number" && policy.sellerInstallments > 1
        ? ` em ${policy.sellerInstallments} parcelas`
        : "";
    return `${rate}% de comissão${parcelas}`;
  }
  if (typeof policy.percent === "number") return `${policy.percent}% sobre a mensalidade`;
  if (typeof raw.published === "boolean" || raw.policy) return "Política publicada pela Diretoria";
  return null;
}

/** Argumentos da RPC pública: (p_product_code text, p_on date default null). Sem p_empresa_id. */
export function productPolicyRpcArgs(productCode: string): { p_product_code: string } {
  return { p_product_code: productCode };
}

function ProductCommissionRow({
  empresaId,
  productCode,
  mobimedicalText,
}: {
  empresaId: string;
  productCode: VenderProductCode;
  mobimedicalText: string;
}) {
  const policy = useQuery({
    queryKey: ["vender-product-commission-policy", empresaId, productCode],
    enabled: productCode !== "MOBIMEDICAL",
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const { data, error } = await rawRpc(
        "eva_product_commission_policy",
        productPolicyRpcArgs(productCode),
      );
      if (error) return null;
      return readProductPolicyText(data);
    },
  });
  const text =
    productCode === "MOBIMEDICAL"
      ? mobimedicalText
      : policy.isLoading
        ? "Buscando a política…"
        : (policy.data ?? COMMISSION_UNDEFINED_TEXT);
  return (
    <div className="flex flex-wrap items-start justify-between gap-1 px-4 py-3 text-sm">
      <span className="font-medium">{VENDER_PRODUCT_LABEL[productCode]}</span>
      <span className="max-w-full text-muted-foreground sm:max-w-[65%] sm:text-right">{text}</span>
    </div>
  );
}

export default function VenderVendasV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? getSelectedEmpresaId(userId);
  const [filters, setFilters] = useState<VendasFilters>(EMPTY_VENDAS_FILTERS);

  const workspace = useEvaV11ReadModel<EvaSellerWorkspaceSummary>({
    name: "eva_seller_workspace_summary",
    args: { p_empresa_id: empresaId },
    enabled: Boolean(empresaId),
    staleTime: 30_000,
    queryOptions: { retry: false },
  });
  const proposals = useQuery({
    queryKey: ["seller-my-proposals", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    refetchInterval: 30_000,
    queryFn: () => listMyProposals(empresaId!),
  });
  const commission = useQuery({
    queryKey: ["seller-commission-preview", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchSellerCommissionPreview(empresaId!),
  });
  const franchise = useQuery({
    queryKey: ["seller-franchise-commission", empresaId, userId],
    enabled: Boolean(empresaId && userId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchFranchiseCommission(empresaId!),
  });
  const ranking = useQuery({
    queryKey: ["seller-sales-ranking", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchTeamRanking(empresaId!),
  });

  const items = useMemo(() => proposals.data ?? [], [proposals.data]);
  const filtered = useMemo(() => filterProposals(items, filters), [items, filters]);

  const preview =
    commission.data && commission.data !== COMMISSION_NOT_A_SELLER ? commission.data : null;
  const goalPreview = preview && preview.status !== "not_franchise_seller" ? preview : null;
  const quota = workspace.data?.quota ?? null;
  const goalPercent = goalPreview
    ? (goalPreview.goalProgressPercent ?? null)
    : (quota?.attainmentPercent ?? null);
  const goalText =
    goalPercent !== null && (goalPreview?.goalCents || (quota && quota.targetCents > 0))
      ? `Meta do mês: ${formatPercent(goalPercent)}`
      : "Meta do mês: sem meta definida";
  const dueCents = franchise.data
    ? franchise.data.comissaoDoMesCents
    : preview
      ? preview.commissionDueCents
      : null;
  const commissionText =
    dueCents !== null
      ? `Comissão a receber no mês: ${formatCents(dueCents)}`
      : commission.isLoading
        ? "Comissão do mês: calculando…"
        : "Comissão do mês: ainda sem prévia";
  const mobimedicalText = franchise.data
    ? `${formatCents(franchise.data.comissaoDoMesCents)} no mês e ${formatCents(franchise.data.comissaoPrevistaCents)} previstos`
    : preview
      ? `${formatCents(preview.commissionDueCents)} no mês e ${formatCents(preview.upcomingCents)} nos próximos meses`
      : COMMISSION_UNDEFINED_TEXT;

  const loading = runtime.isLoading || (proposals.isLoading && Boolean(empresaId));
  const selectClass =
    "min-h-11 w-full rounded-[0.9rem] border border-input bg-background px-3 text-sm";

  return (
    <div className="space-y-5 pb-10">
      <p className="text-sm text-muted-foreground">
        Suas propostas, do envio até o pagamento. Só você vê estes números.
      </p>
      <p className="rounded-[1.35rem] border border-eva-v-border px-4 py-3 text-sm font-medium">
        {goalText} · {commissionText}
      </p>

      <div className="grid gap-3 sm:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_minmax(0,1fr)]">
        <div className="relative">
          <Label htmlFor="vendas-busca" className="sr-only">
            Buscar proposta
          </Label>
          <Search
            className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
            aria-hidden="true"
          />
          <Input
            id="vendas-busca"
            className="min-h-11 pl-9"
            placeholder="Buscar por cliente ou empresa"
            value={filters.query}
            onChange={(event) => setFilters({ ...filters, query: event.target.value })}
          />
        </div>
        <div>
          <Label htmlFor="vendas-status" className="sr-only">
            Status da proposta
          </Label>
          <select
            id="vendas-status"
            className={selectClass}
            value={filters.status}
            onChange={(event) =>
              setFilters({ ...filters, status: event.target.value as VendasFilters["status"] })
            }
          >
            <option value="">Todos os status</option>
            {(Object.keys(STATUS_FILTER_LABEL) as ProposalStatus[]).map((status) => (
              <option key={status} value={status}>
                {STATUS_FILTER_LABEL[status]}
              </option>
            ))}
          </select>
        </div>
        <div>
          <Label htmlFor="vendas-produto" className="sr-only">
            Produto
          </Label>
          <select
            id="vendas-produto"
            className={selectClass}
            value={filters.product}
            onChange={(event) =>
              setFilters({ ...filters, product: event.target.value as VendasFilters["product"] })
            }
          >
            <option value="">Todos os produtos</option>
            {VENDER_PRODUCT_CODES.map((code) => (
              <option key={code} value={code}>
                {VENDER_PRODUCT_LABEL[code]}
              </option>
            ))}
          </select>
        </div>
      </div>

      {loading ? (
        <LoadingState rows={3} label="Carregando suas vendas" />
      ) : proposals.isError ? (
        <ErrorDataState
          title="Não foi possível carregar suas propostas"
          onRetry={() => void proposals.refetch()}
        />
      ) : items.length === 0 ? (
        <EmptyDataState
          title="Nenhuma proposta ainda"
          description="Abra um atendimento em Hoje e use a aba Venda para montar a proposta. Ela aparece aqui assim que for enviada."
          action={
            <Button asChild className="min-h-11">
              <Link to="/vender">Ir para Hoje</Link>
            </Button>
          }
        />
      ) : filtered.length === 0 ? (
        <EmptyDataState
          title="Nenhuma proposta neste filtro"
          description="Limpe a busca ou troque o status e o produto para ver mais propostas."
          action={
            <Button
              variant="outline"
              className="min-h-11"
              onClick={() => setFilters(EMPTY_VENDAS_FILTERS)}
            >
              Limpar filtros
            </Button>
          }
        />
      ) : (
        <ProposalList items={filtered} />
      )}

      {empresaId ? (
        <div className="overflow-hidden rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised">
          <div className="border-b border-eva-v-border px-4 py-3">
            <h2 className="font-semibold">Comissão por produto</h2>
            <p className="text-xs text-muted-foreground">
              Prévia. O valor final sai no fechamento do mês.
            </p>
          </div>
          <div className="divide-y divide-border/60">
            {VENDER_PRODUCT_CODES.map((code) => (
              <ProductCommissionRow
                key={code}
                empresaId={empresaId}
                productCode={code}
                mobimedicalText={mobimedicalText}
              />
            ))}
          </div>
        </div>
      ) : null}

      {ranking.data?.enabled && ranking.data.items.length > 0 ? (
        <details className="rounded-[1.35rem] border border-eva-v-border">
          <summary className="min-h-11 cursor-pointer px-4 py-3 text-sm font-medium">
            Ranking da equipe (opcional)
          </summary>
          <ol className="divide-y divide-border/60 border-t border-eva-v-border">
            {ranking.data.items.map((row) => (
              <li
                key={row.userId}
                className="flex flex-wrap justify-between gap-2 px-4 py-3 text-sm"
              >
                <span className={row.isMe ? "font-semibold" : undefined}>
                  {row.position}º {row.isMe ? "Você" : row.name}
                </span>
                <span className="text-muted-foreground">{formatCents(row.receivedCents)}</span>
              </li>
            ))}
          </ol>
        </details>
      ) : null}
    </div>
  );
}
