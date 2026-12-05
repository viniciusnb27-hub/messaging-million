import { useMemo, useState } from "react";
import { MessageCircle, Phone, Search, UsersRound } from "lucide-react";
import { Link } from "react-router-dom";
import { useQuery } from "@tanstack/react-query";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { ResponsiveDataView, StatusBadge } from "@/components/eva";
import { CLIENT_STATUSES, CLIENT_STATUS_LABEL, ClientStatusBadge } from "@/components/eva/ds";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds";
import {
  HealthDot,
  LEVEL_LABEL,
  HEALTH_RANK,
  computeHealth,
  type HealthLevel,
} from "@/components/eva/vender/HealthDot";
import { usePublishSearchLeads } from "@/components/eva/vender/VenderWorkspaceShell";
import { useLeadPortfolio } from "@/components/eva/LeadOwnershipPortfolio";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { supabase } from "@/integrations/supabase/client";
import { customerCockpitScope } from "@/lib/eva/customer-cockpit-query";
import { EMPTY_LEAD_OWNERSHIP_FILTERS, type LeadOwnershipFilters } from "@/lib/eva/lead-ownership";
import {
  VENDER_PRODUCT_CODES,
  VENDER_PRODUCT_LABEL,
  venderLeadHref,
  type VenderProductCode,
} from "@/lib/eva/vender/contract";
import type { ClientStatus } from "@/components/eva/ds";

export type CarteiraRow = {
  leadId: string;
  name: string;
  phone: string | null;
  email: string | null;
  status: ClientStatus | null;
  productCode: VenderProductCode | null;
  updatedAt: string | null;
  nextActionAt: string | null;
};

export type CarteiraFilters = {
  query: string;
  status: ClientStatus | "";
  product: VenderProductCode | "";
};

export const EMPTY_CARTEIRA_FILTERS: CarteiraFilters = { query: "", status: "", product: "" };

const digits = (value: string | null) => (value ?? "").replace(/\D/g, "");

/** Filtra a carteira por busca, status e produto (a busca olha nome, telefone e e-mail). */
export function filterCarteira(rows: readonly CarteiraRow[], filters: CarteiraFilters) {
  const needle = filters.query.trim().toLocaleLowerCase("pt-BR");
  const needleDigits = digits(filters.query);
  return rows.filter((row) => {
    if (filters.status && row.status !== filters.status) return false;
    if (filters.product && row.productCode !== filters.product) return false;
    if (!needle) return true;
    if (row.name.toLocaleLowerCase("pt-BR").includes(needle)) return true;
    if ((row.email ?? "").toLocaleLowerCase("pt-BR").includes(needle)) return true;
    return needleDigits.length >= 3 && digits(row.phone).includes(needleDigits);
  });
}

/** Número com DDI 55 quando vier só DDD + número. */
function phoneWithCountry(phone: string | null) {
  const d = digits(phone);
  if (!d) return null;
  return d.length === 10 || d.length === 11 ? `55${d}` : d;
}

export type QuickAction = "cobrar" | "renovar" | "upgrade" | "ligar";

export type PrimaryAction = "cobrar" | "renovar" | "abrir";

/** Um botão principal por status: Cobrar, Renovar ou Abrir. */
export function primaryActionFor(row: Pick<CarteiraRow, "status">): PrimaryAction {
  if (row.status === "INADIMPLENTE" || row.status === "SUSPENSO") return "cobrar";
  if (row.status === "PAGANTE" || row.status === "CORTESIA" || row.status === "DEGUSTACAO") {
    return "renovar";
  }
  return "abrir";
}

const PRIMARY_LABEL: Record<PrimaryAction, string> = {
  cobrar: "Ver cobrança",
  renovar: "Renovar",
  abrir: "Abrir",
};

/** Quais ações rápidas fazem sentido para o status do cliente. */
export function quickActionsFor(row: Pick<CarteiraRow, "status" | "phone">): QuickAction[] {
  const actions: QuickAction[] = [];
  const { status } = row;
  if (status === "INADIMPLENTE" || status === "SUSPENSO") actions.push("cobrar");
  if (status === "PAGANTE" || status === "CORTESIA" || status === "DEGUSTACAO") {
    actions.push("renovar");
  }
  if (status === "PAGANTE" || status === "DEGUSTACAO" || status === "CORTESIA") {
    actions.push("upgrade");
  }
  if (phoneWithCountry(row.phone)) actions.push("ligar");
  return actions;
}

const ACTION_LABEL: Record<Exclude<QuickAction, "ligar">, string> = {
  cobrar: "Ver cobrança",
  renovar: "Renovar",
  upgrade: "Oferecer plano maior",
};

function RowActions({ row }: { row: CarteiraRow }) {
  const actions = quickActionsFor(row);
  const international = phoneWithCountry(row.phone);
  const primary = primaryActionFor(row);
  const upgrade = actions.includes("upgrade");
  return (
    <div className="flex flex-wrap items-center gap-2">
      <Button
        asChild
        className="min-h-11 bg-eva-v-action text-eva-v-action-foreground hover:bg-eva-v-action/90"
      >
        <Link to={venderLeadHref(row.leadId, "cliente")}>{PRIMARY_LABEL[primary]}</Link>
      </Button>
      {upgrade ? (
        <Button asChild variant="outline" className="min-h-11">
          <Link to={venderLeadHref(row.leadId, "cliente")}>{ACTION_LABEL.upgrade}</Link>
        </Button>
      ) : null}
      {international ? (
        <>
          <Button asChild variant="ghost" className="min-h-11 min-w-11">
            <a href={`tel:+${international}`} aria-label={`Ligar para ${row.name}`}>
              <Phone className="size-4" aria-hidden="true" />
            </a>
          </Button>
          <Button asChild variant="ghost" className="min-h-11 min-w-11">
            <Link
              to={venderLeadHref(row.leadId, "conversa")}
              aria-label={`Abrir a conversa de ${row.name}`}
            >
              <MessageCircle className="size-4" aria-hidden="true" />
            </Link>
          </Button>
        </>
      ) : null}
    </div>
  );
}

function healthOf(row: CarteiraRow) {
  return computeHealth({
    status: row.status,
    lastInteractionAt: row.updatedAt,
    nextActionAt: row.nextActionAt,
  });
}

/** Vermelho primeiro, depois amarelo e verde; dentro do nível mantém a ordem original. */
export function sortByHealth(rows: readonly CarteiraRow[]): CarteiraRow[] {
  const rank = new Map(rows.map((row) => [row.leadId, HEALTH_RANK[healthOf(row).level]]));
  return [...rows].sort((a, b) => (rank.get(b.leadId) ?? 0) - (rank.get(a.leadId) ?? 0));
}

function RowHealth({ row }: { row: CarteiraRow }) {
  const health = healthOf(row);
  const level: HealthLevel = health.level;
  return (
    <span className="inline-flex items-center gap-2">
      <HealthDot level={level} signals={health.signals} />
      <span className="text-xs">{LEVEL_LABEL[level]}</span>
    </span>
  );
}

function ProductChip({ code }: { code: VenderProductCode | null }) {
  if (!code) return null;
  return <StatusBadge tone="neutral">{VENDER_PRODUCT_LABEL[code]}</StatusBadge>;
}

/** Carteira em tabela (desktop) e cartões (celular). Sem busca de dados: recebe as linhas prontas. */
export function CarteiraView({ rows }: { rows: readonly CarteiraRow[] }) {
  const table = (
    <div className="overflow-x-auto rounded-[1.35rem] border border-eva-v-border">
      <table className="w-full text-sm">
        <thead className="bg-muted/40 text-left text-xs text-muted-foreground">
          <tr>
            <th className="px-3 py-3" scope="col">
              Saúde
            </th>
            <th className="px-3 py-3" scope="col">
              Cliente
            </th>
            <th className="px-3 py-3" scope="col">
              Status
            </th>
            <th className="px-3 py-3" scope="col">
              Produto
            </th>
            <th className="px-3 py-3" scope="col">
              Ações
            </th>
          </tr>
        </thead>
        <tbody className="divide-y divide-border/60">
          {rows.map((row) => (
            <tr key={row.leadId}>
              <td className="px-3 py-3">
                <RowHealth row={row} />
              </td>
              <td className="px-3 py-3">
                <Link
                  to={venderLeadHref(row.leadId, "cliente")}
                  className="font-medium hover:underline"
                >
                  {row.name}
                </Link>
                {row.phone ? <p className="text-xs text-muted-foreground">{row.phone}</p> : null}
              </td>
              <td className="px-3 py-3">
                <ClientStatusBadge status={row.status} />
              </td>
              <td className="px-3 py-3">
                <ProductChip code={row.productCode} />
              </td>
              <td className="px-3 py-3">
                <RowActions row={row} />
              </td>
            </tr>
          ))}
        </tbody>
      </table>
    </div>
  );
  const cards = (
    <ul className="space-y-3">
      {rows.map((row) => (
        <li key={row.leadId} className="rounded-[1.35rem] border border-eva-v-border p-4">
          <div className="flex items-start gap-3">
            <div className="min-w-0 flex-1">
              <Link
                to={venderLeadHref(row.leadId, "cliente")}
                className="block min-h-11 truncate py-2 font-medium"
              >
                {row.name}
              </Link>
              <div className="flex flex-wrap items-center gap-2">
                <RowHealth row={row} />
                <ClientStatusBadge status={row.status} />
                <ProductChip code={row.productCode} />
              </div>
            </div>
          </div>
          <div className="mt-3">
            <RowActions row={row} />
          </div>
        </li>
      ))}
    </ul>
  );
  return <ResponsiveDataView table={table} cards={cards} />;
}

function FilterBar({
  filters,
  onChange,
}: {
  filters: CarteiraFilters;
  onChange: (next: CarteiraFilters) => void;
}) {
  const selectClass =
    "min-h-11 w-full rounded-[0.9rem] border border-input bg-background px-3 text-sm";
  return (
    <div className="grid gap-3 sm:grid-cols-[minmax(0,1.4fr)_minmax(0,1fr)_minmax(0,1fr)]">
      <div className="relative">
        <Label htmlFor="carteira-busca" className="sr-only">
          Buscar cliente
        </Label>
        <Search
          className="pointer-events-none absolute left-3 top-1/2 size-4 -translate-y-1/2 text-muted-foreground"
          aria-hidden="true"
        />
        <Input
          id="carteira-busca"
          value={filters.query}
          onChange={(event) => onChange({ ...filters, query: event.target.value })}
          placeholder="Buscar por nome, telefone ou e-mail"
          className="min-h-11 pl-9"
        />
      </div>
      <div>
        <Label htmlFor="carteira-status" className="sr-only">
          Status do cliente
        </Label>
        <select
          id="carteira-status"
          className={selectClass}
          value={filters.status}
          onChange={(event) =>
            onChange({ ...filters, status: event.target.value as CarteiraFilters["status"] })
          }
        >
          <option value="">Todos os status</option>
          {CLIENT_STATUSES.map((status) => (
            <option key={status} value={status}>
              {CLIENT_STATUS_LABEL[status]}
            </option>
          ))}
        </select>
      </div>
      <div>
        <Label htmlFor="carteira-produto" className="sr-only">
          Produto
        </Label>
        <select
          id="carteira-produto"
          className={selectClass}
          value={filters.product}
          onChange={(event) =>
            onChange({ ...filters, product: event.target.value as CarteiraFilters["product"] })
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
  );
}

type PipelineLookup = {
  select(columns: string): {
    in(column: string, values: readonly string[]): PromiseLike<{ data: unknown; error: unknown }>;
  };
};
const db = supabase as unknown as { from(name: string): PipelineLookup };

function toProductCode(value: unknown): VenderProductCode | null {
  const upper = typeof value === "string" ? value.toUpperCase() : "";
  return (VENDER_PRODUCT_CODES as readonly string[]).includes(upper)
    ? (upper as VenderProductCode)
    : null;
}

/** Produto do lead = `product_key` do pipeline do lead. Falha não esconde a lista. */
function useLeadProducts(leadIds: readonly string[]) {
  const key = leadIds.join(",");
  return useQuery({
    queryKey: ["vender-carteira-products", key],
    enabled: leadIds.length > 0,
    staleTime: 60_000,
    retry: false,
    queryFn: async () => {
      const map = new Map<string, VenderProductCode>();
      try {
        const leads = await db.from("crm_leads").select("id,pipeline_id").in("id", leadIds);
        const leadRows = (Array.isArray(leads.data) ? leads.data : []) as Array<{
          id: string;
          pipeline_id: string | null;
        }>;
        const pipelineIds = [...new Set(leadRows.map((r) => r.pipeline_id).filter(Boolean))];
        if (pipelineIds.length === 0) return map;
        const pipes = await db
          .from("pipelines")
          .select("id,product_key")
          .in("id", pipelineIds as string[]);
        const pipeRows = (Array.isArray(pipes.data) ? pipes.data : []) as Array<{
          id: string;
          product_key: string | null;
        }>;
        const byPipeline = new Map(pipeRows.map((p) => [p.id, toProductCode(p.product_key)]));
        for (const lead of leadRows) {
          const code = lead.pipeline_id ? byPipeline.get(lead.pipeline_id) : null;
          if (code) map.set(lead.id, code);
        }
      } catch {
        return map;
      }
      return map;
    },
  });
}

export default function VenderClientesV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const scope = customerCockpitScope(runtime.data ?? null);
  const [filters, setFilters] = useState<CarteiraFilters>(EMPTY_CARTEIRA_FILTERS);
  // O filtro de status vai ao servidor (limite de 500 ids); busca e produto filtram na tela.
  const portfolioFilters = useMemo<LeadOwnershipFilters>(
    () => ({ ...EMPTY_LEAD_OWNERSHIP_FILTERS, status: filters.status }),
    [filters.status],
  );
  const portfolio = useLeadPortfolio({
    empresaId,
    ownOnlyUserId: scope.ownOnly ? scope.userId : null,
    filters: portfolioFilters,
  });
  const products = useLeadProducts(portfolio.rows.map((row) => row.id));

  const rows = useMemo<CarteiraRow[]>(
    () =>
      portfolio.rows.map((lead) => ({
        leadId: lead.id,
        name: lead.contact_name,
        phone: lead.contact_number,
        email: lead.primary_email,
        status: portfolio.statusOf(lead.id),
        productCode: products.data?.get(lead.id) ?? null,
        updatedAt: lead.updated_at,
        nextActionAt: lead.next_action_at,
      })),
    // statusOf muda de identidade a cada render; as linhas dependem dos dados, não dela.
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [portfolio.rows, products.data, portfolio.statusAvailable],
  );
  const filtered = useMemo(() => sortByHealth(filterCarteira(rows, filters)), [rows, filters]);
  const searchLeads = useMemo(
    () =>
      rows.map((row) => ({
        leadId: row.leadId,
        contactName: row.name,
        contactNumber: row.phone,
        productCode: row.productCode,
      })),
    [rows],
  );
  usePublishSearchLeads(searchLeads);
  const loading = runtime.isLoading || portfolio.isLoading;

  return (
    <div className="space-y-5 pb-10">
      <p className="text-sm text-muted-foreground">
        Seus clientes com o semáforo de cada um. Verde está tudo certo; amarelo pede atenção;
        vermelho pede que você aja hoje.
      </p>
      <FilterBar filters={filters} onChange={setFilters} />
      {portfolio.statusTruncated ? (
        <p className="text-xs text-muted-foreground">
          Mostrando os primeiros 500 clientes deste status.
        </p>
      ) : null}
      {loading ? (
        <LoadingState rows={3} label="Carregando a carteira" />
      ) : portfolio.isError ? (
        <ErrorDataState title="Não foi possível carregar a carteira" onRetry={portfolio.refetch} />
      ) : filtered.length === 0 ? (
        <EmptyDataState
          title={
            rows.length === 0 ? "Sua carteira ainda está vazia" : "Nenhum cliente neste filtro"
          }
          description={
            rows.length === 0
              ? "Os clientes das suas vendas aparecem aqui, cada um com o seu semáforo. Comece pela tela Hoje."
              : "Limpe a busca ou troque o status e o produto para ver mais clientes."
          }
          action={
            rows.length === 0 ? (
              <Button asChild className="min-h-11">
                <Link to="/vender">
                  <UsersRound className="mr-2 size-4" aria-hidden="true" />
                  Ir para Hoje
                </Link>
              </Button>
            ) : (
              <Button
                variant="outline"
                className="min-h-11"
                onClick={() => setFilters(EMPTY_CARTEIRA_FILTERS)}
              >
                Limpar filtros
              </Button>
            )
          }
        />
      ) : (
        <>
          <CarteiraView rows={filtered} />
          {portfolio.hasNextPage ? (
            <Button
              variant="outline"
              className="min-h-11"
              disabled={portfolio.isFetchingNextPage}
              onClick={portfolio.fetchNextPage}
            >
              {portfolio.isFetchingNextPage ? "Carregando…" : "Carregar mais clientes"}
            </Button>
          ) : null}
        </>
      )}
    </div>
  );
}
