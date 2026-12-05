import { useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { CircleDollarSign, Landmark, PieChart, TrendingUp, TriangleAlert } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { Skeleton } from "@/components/ui/skeleton";
import {
  EmptyState,
  GlassCard,
  MetricCard,
  ResponsiveDataView,
  StatusBadge,
} from "@/components/eva";
import { V11ReadModelError } from "@/components/eva/V11ReadModelState";
import { callEvaV11Command, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import {
  costCenterErrorMessage,
  currentMonthInSaoPaulo,
  formatBpsAsPercent,
  isOwnerRequiredError,
  normalizeCostCenterConfig,
  normalizeCostCenterResult,
  validateAllocationDraft,
  type CostCenterConfigView,
  type CostCenterOption,
  type CostCenterSupplier,
} from "@/lib/eva/v11/finance-cost-centers";

const CONFIG_KEY = "eva_finance_cost_center_config";
const RESULT_KEY = "eva_finance_cost_center_result";

export function FinanceCostCentersSection({ empresaId }: { empresaId: string }) {
  const queryClient = useQueryClient();
  const [month, setMonth] = useState(currentMonthInSaoPaulo());
  const configQuery = useEvaV11ReadModel<unknown>({
    name: CONFIG_KEY,
    args: { p_empresa_id: empresaId },
    queryOptions: { retry: (count, error) => !isOwnerRequiredError(error) && count < 2 },
  });
  const resultQuery = useEvaV11ReadModel<unknown>({
    name: RESULT_KEY,
    args: { p_empresa_id: empresaId, p_month: `${month}-01` },
    enabled: configQuery.isSuccess,
  });

  const refresh = () => {
    void queryClient.invalidateQueries({ queryKey: ["eva-v11", CONFIG_KEY] });
    void queryClient.invalidateQueries({ queryKey: ["eva-v11", RESULT_KEY] });
    void queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_finance_centers_summary"] });
  };

  const setupMutation = useMutation({
    mutationFn: () =>
      callEvaV11Command("eva_finance_cost_center_setup_defaults", { p_empresa_id: empresaId }),
    onSuccess: () => {
      toast.success("Centros padrão criados");
      refresh();
    },
    onError: (error) => toast.error(costCenterErrorMessage(error)),
  });

  if (configQuery.isLoading) {
    return <Skeleton className="h-48 w-full rounded-2xl" />;
  }
  if (configQuery.isError) {
    if (isOwnerRequiredError(configQuery.error)) {
      return (
        <GlassCard className="p-5">
          <h2 className="font-semibold">Lucro e custo por negócio</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Só a Diretoria vê e ajusta o resultado por negócio.
          </p>
        </GlassCard>
      );
    }
    return (
      <V11ReadModelError
        message="Não consegui carregar os centros de custo."
        onRetry={() => void configQuery.refetch()}
      />
    );
  }

  const config = normalizeCostCenterConfig(configQuery.data);
  if (!config.centers.length) {
    return (
      <EmptyState
        icon={PieChart}
        title="Lucro e custo por negócio"
        description="Crie os centros Telemedicina, MobiPedidos, FreeMobi, GestorFlow e Corporativo para ratear as contas de infraestrutura e ver a margem de cada negócio."
        action={
          <Button
            className="min-h-11"
            onClick={() => setupMutation.mutate()}
            disabled={setupMutation.isPending}
          >
            Criar centros padrão
          </Button>
        }
      />
    );
  }

  return (
    <div className="space-y-6">
      {!config.enabled ? (
        <GlassCard className="flex items-start gap-3 p-4">
          <TriangleAlert className="mt-0.5 size-4 shrink-0 text-warning" aria-hidden="true" />
          <p className="text-sm text-muted-foreground">
            Rateio automático desligado: contas a pagar novas ainda não ganham centro sozinhas. O
            resultado abaixo já usa o rateio cadastrado.
          </p>
        </GlassCard>
      ) : null}
      <CostCenterResult
        month={month}
        onMonthChange={setMonth}
        data={resultQuery.data}
        isLoading={resultQuery.isLoading}
        isError={resultQuery.isError}
        onRetry={() => void resultQuery.refetch()}
      />
      <AllocationEditor empresaId={empresaId} config={config} onSaved={refresh} />
      <CenterEditor empresaId={empresaId} config={config} onSaved={refresh} />
    </div>
  );
}

function CostCenterResult({
  month,
  onMonthChange,
  data,
  isLoading,
  isError,
  onRetry,
}: {
  month: string;
  onMonthChange: (value: string) => void;
  data: unknown;
  isLoading: boolean;
  isError: boolean;
  onRetry: () => void;
}) {
  const monthInput = (
    <div className="flex items-center gap-2">
      <Label htmlFor="cost-center-month" className="text-sm text-muted-foreground">
        Mês
      </Label>
      <Input
        id="cost-center-month"
        type="month"
        className="h-11 w-44"
        value={month}
        onChange={(event) => {
          if (event.target.value) onMonthChange(event.target.value);
        }}
      />
    </div>
  );

  if (isLoading) return <Skeleton className="h-64 w-full rounded-2xl" />;
  if (isError) {
    return (
      <V11ReadModelError message="Não consegui calcular o resultado do mês." onRetry={onRetry} />
    );
  }
  const result = normalizeCostCenterResult(data);

  return (
    <div className="space-y-4">
      <section className="grid gap-4 md:grid-cols-2 xl:grid-cols-4" aria-label="Resultado do mês">
        <MetricCard
          label="Receita por negócio"
          value={formatMoneyCents(result.totals.revenueCents)}
          helper="Só a receita com produto ou centro definido"
          icon={TrendingUp}
          tone="success"
        />
        <MetricCard
          label="Custo rateado"
          value={formatMoneyCents(result.totals.costCents)}
          helper="Contas a pagar do mês divididas pelo rateio"
          icon={CircleDollarSign}
          tone="neutral"
        />
        <MetricCard
          label="Margem dos negócios"
          value={formatMoneyCents(result.totals.marginCents)}
          helper="Receita menos deduções e custo"
          icon={PieChart}
          tone={result.totals.marginCents < 0 ? "danger" : "info"}
        />
        <MetricCard
          label="Sem centro"
          value={formatMoneyCents(result.unassigned.costCents)}
          helper={`${result.unassigned.payableCount} conta(s) sem rateio; receita sem centro ${formatMoneyCents(result.unassigned.revenueCents)}`}
          icon={Landmark}
          tone={
            result.unassigned.costCents || result.unassigned.revenueCents ? "warning" : "neutral"
          }
        />
      </section>

      <GlassCard className="p-5">
        <ResponsiveDataView
          title="Lucro e custo por negócio"
          description="Receita do razão gerencial e custo das contas a pagar, por centro. O que não tem centro fica fora, sem ser espalhado."
          actions={monthInput}
          empty={
            result.centers.length ? undefined : (
              <EmptyState title="Sem centros" description="Crie os centros padrão primeiro." />
            )
          }
          table={
            <table className="w-full text-sm">
              <thead className="text-left text-muted-foreground">
                <tr className="border-b border-border/70">
                  <th className="py-2 pr-4 font-medium">Negócio</th>
                  <th className="py-2 pr-4 text-right font-medium">Receita</th>
                  <th className="py-2 pr-4 text-right font-medium">Deduções</th>
                  <th className="py-2 pr-4 text-right font-medium">Custo</th>
                  <th className="py-2 pr-4 text-right font-medium">Margem</th>
                  <th className="py-2 text-right font-medium">Margem %</th>
                </tr>
              </thead>
              <tbody>
                {result.centers.map((row) => (
                  <tr key={row.id} className="border-b border-border/50">
                    <td className="py-3 pr-4">
                      <span className="font-medium text-foreground">{row.name}</span>
                      {!row.active ? (
                        <span className="ml-2 text-muted-foreground">(inativo)</span>
                      ) : null}
                    </td>
                    <td className="py-3 pr-4 text-right">{formatMoneyCents(row.revenueCents)}</td>
                    <td className="py-3 pr-4 text-right">
                      {formatMoneyCents(row.deductionsCents)}
                    </td>
                    <td className="py-3 pr-4 text-right">{formatMoneyCents(row.costCents)}</td>
                    <td
                      className={
                        row.marginCents < 0
                          ? "py-3 pr-4 text-right text-destructive"
                          : "py-3 pr-4 text-right"
                      }
                    >
                      {formatMoneyCents(row.marginCents)}
                    </td>
                    <td className="py-3 text-right">{formatBpsAsPercent(row.marginBps)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          }
          cards={
            <div className="space-y-3">
              {result.centers.map((row) => (
                <div key={row.id} className="rounded-lg border border-border/70 p-4">
                  <p className="font-medium text-foreground">{row.name}</p>
                  <dl className="mt-2 grid grid-cols-2 gap-2 text-sm">
                    <dt className="text-muted-foreground">Receita</dt>
                    <dd className="text-right">{formatMoneyCents(row.revenueCents)}</dd>
                    <dt className="text-muted-foreground">Custo</dt>
                    <dd className="text-right">{formatMoneyCents(row.costCents)}</dd>
                    <dt className="text-muted-foreground">Margem</dt>
                    <dd
                      className={row.marginCents < 0 ? "text-right text-destructive" : "text-right"}
                    >
                      {formatMoneyCents(row.marginCents)} ({formatBpsAsPercent(row.marginBps)})
                    </dd>
                  </dl>
                </div>
              ))}
            </div>
          }
        />
        <p className="mt-4 text-xs text-muted-foreground">
          Conferência com o DRE do mês: receita bruta{" "}
          {formatMoneyCents(result.dre.grossRevenueCents)}, custos diretos{" "}
          {formatMoneyCents(result.dre.directCostsCents)}, despesas operacionais{" "}
          {formatMoneyCents(result.dre.operatingExpensesCents)}.
        </p>
      </GlassCard>
    </div>
  );
}

function sharesSummary(supplier: CostCenterSupplier, centers: CostCenterOption[]) {
  if (!supplier.shares.length) return "Sem rateio: a conta fica sem centro";
  return supplier.shares
    .map((share) => {
      const center = centers.find((item) => item.id === share.centerId);
      return `${center?.name ?? "Centro"} ${formatBpsAsPercent(share.shareBps)}`;
    })
    .join(" · ");
}

function AllocationEditor({
  empresaId,
  config,
  onSaved,
}: {
  empresaId: string;
  config: CostCenterConfigView;
  onSaved: () => void;
}) {
  const [editing, setEditing] = useState<string | null>(null);
  const [draft, setDraft] = useState<Record<string, string>>({});
  const activeCenters = config.centers.filter((center) => center.active);
  const validation = validateAllocationDraft(draft);

  const saveMutation = useMutation({
    mutationFn: (supplierKey: string) =>
      callEvaV11Command("eva_finance_cost_allocation_set", {
        p_empresa_id: empresaId,
        p_supplier_key: supplierKey,
        p_shares: validation.shares,
      }),
    onSuccess: () => {
      toast.success("Rateio salvo");
      setEditing(null);
      onSaved();
    },
    onError: (error) => toast.error(costCenterErrorMessage(error)),
  });

  const startEditing = (supplier: CostCenterSupplier) => {
    const next: Record<string, string> = {};
    for (const center of activeCenters) {
      const share = supplier.shares.find((item) => item.centerId === center.id);
      next[center.id] = share ? String(share.shareBps / 100).replace(".", ",") : "";
    }
    setDraft(next);
    setEditing(supplier.key);
  };

  return (
    <GlassCard className="p-5">
      <h2 className="font-semibold">Rateio por fornecedor</h2>
      <p className="mt-1 text-sm text-muted-foreground">
        Como cada conta compartilhada é dividida entre os negócios. Precisa somar 100%.
      </p>
      <div className="mt-4 divide-y divide-border/70">
        {config.suppliers.map((supplier) => (
          <div key={supplier.key} className="py-4">
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="min-w-0">
                <p className="font-medium text-foreground">{supplier.label}</p>
                <p className="mt-1 text-sm text-muted-foreground">
                  {sharesSummary(supplier, config.centers)}
                </p>
              </div>
              {editing === supplier.key ? null : (
                <Button
                  variant="outline"
                  className="min-h-11"
                  onClick={() => startEditing(supplier)}
                >
                  Ajustar rateio
                </Button>
              )}
            </div>
            {editing === supplier.key ? (
              <div className="mt-4 space-y-3">
                <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-3">
                  {activeCenters.map((center) => (
                    <div key={center.id} className="space-y-1">
                      <Label htmlFor={`share-${supplier.key}-${center.id}`}>
                        {center.name} (%)
                      </Label>
                      <Input
                        id={`share-${supplier.key}-${center.id}`}
                        inputMode="decimal"
                        className="h-11"
                        value={draft[center.id] ?? ""}
                        onChange={(event) =>
                          setDraft((current) => ({ ...current, [center.id]: event.target.value }))
                        }
                      />
                    </div>
                  ))}
                </div>
                <p
                  className={validation.error ? "text-sm text-destructive" : "text-sm text-success"}
                  role="status"
                >
                  {validation.error ?? `Total ${formatBpsAsPercent(validation.totalBps)}`}
                </p>
                <div className="flex flex-wrap gap-2">
                  <Button
                    className="min-h-11"
                    disabled={Boolean(validation.error) || saveMutation.isPending}
                    onClick={() => saveMutation.mutate(supplier.key)}
                  >
                    Salvar
                  </Button>
                  <Button variant="ghost" className="min-h-11" onClick={() => setEditing(null)}>
                    Cancelar
                  </Button>
                </div>
              </div>
            ) : null}
          </div>
        ))}
      </div>
    </GlassCard>
  );
}

function CenterEditor({
  empresaId,
  config,
  onSaved,
}: {
  empresaId: string;
  config: CostCenterConfigView;
  onSaved: () => void;
}) {
  const [editing, setEditing] = useState<string | null>(null);
  const [name, setName] = useState("");
  const [active, setActive] = useState(true);
  const [products, setProducts] = useState<string[]>([]);

  const saveMutation = useMutation({
    mutationFn: (center: CostCenterOption) =>
      callEvaV11Command("eva_finance_cost_center_save", {
        p_empresa_id: empresaId,
        p_code: center.code,
        p_name: name,
        p_active: active,
        p_product_keys: products,
      }),
    onSuccess: () => {
      toast.success("Centro salvo");
      setEditing(null);
      onSaved();
    },
    onError: (error) => toast.error(costCenterErrorMessage(error)),
  });

  const startEditing = (center: CostCenterOption) => {
    setName(center.name);
    setActive(center.active);
    setProducts(center.productKeys);
    setEditing(center.id);
  };

  const productName = (key: string) =>
    config.products.find((product) => product.productKey === key)?.name ?? key;

  return (
    <GlassCard className="p-5">
      <h2 className="font-semibold">Centros de custo</h2>
      <p className="mt-1 text-sm text-muted-foreground">
        A receita entra no negócio pelo produto vendido. Produto sem centro fica fora da conta.
      </p>
      <div className="mt-4 divide-y divide-border/70">
        {config.centers.map((center) => (
          <div key={center.id} className="py-4">
            <div className="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div className="min-w-0">
                <div className="flex flex-wrap items-center gap-2">
                  <p className="font-medium text-foreground">{center.name}</p>
                  <StatusBadge tone={center.active ? "success" : "neutral"}>
                    {center.active ? "Ativo" : "Inativo"}
                  </StatusBadge>
                </div>
                <p className="mt-1 text-sm text-muted-foreground">
                  {center.productKeys.length
                    ? `Produtos: ${center.productKeys.map(productName).join(", ")}`
                    : "Nenhum produto ligado"}
                </p>
              </div>
              {editing === center.id ? null : (
                <Button variant="outline" className="min-h-11" onClick={() => startEditing(center)}>
                  Editar
                </Button>
              )}
            </div>
            {editing === center.id ? (
              <div className="mt-4 space-y-4">
                <div className="space-y-1">
                  <Label htmlFor={`center-name-${center.id}`}>Nome do centro</Label>
                  <Input
                    id={`center-name-${center.id}`}
                    className="h-11"
                    value={name}
                    onChange={(event) => setName(event.target.value)}
                  />
                </div>
                <div className="flex items-center gap-3">
                  <Switch
                    id={`center-active-${center.id}`}
                    checked={active}
                    onCheckedChange={setActive}
                  />
                  <Label htmlFor={`center-active-${center.id}`}>Centro ativo</Label>
                </div>
                <fieldset className="space-y-2">
                  <legend className="text-sm font-medium">
                    Produtos que levam receita para cá
                  </legend>
                  {config.products.map((product) => (
                    <div key={product.productKey} className="flex min-h-11 items-center gap-3">
                      <Checkbox
                        id={`center-product-${center.id}-${product.productKey}`}
                        checked={products.includes(product.productKey)}
                        onCheckedChange={(checked) =>
                          setProducts((current) =>
                            checked === true
                              ? [...current, product.productKey]
                              : current.filter((key) => key !== product.productKey),
                          )
                        }
                      />
                      <Label htmlFor={`center-product-${center.id}-${product.productKey}`}>
                        {product.name}
                      </Label>
                    </div>
                  ))}
                </fieldset>
                <div className="flex flex-wrap gap-2">
                  <Button
                    className="min-h-11"
                    disabled={saveMutation.isPending || name.trim().length < 2}
                    onClick={() => saveMutation.mutate(center)}
                  >
                    Salvar
                  </Button>
                  <Button variant="ghost" className="min-h-11" onClick={() => setEditing(null)}>
                    Cancelar
                  </Button>
                </div>
              </div>
            ) : null}
          </div>
        ))}
      </div>
    </GlassCard>
  );
}
