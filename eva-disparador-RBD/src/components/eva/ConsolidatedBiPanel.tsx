import { useEffect, useRef, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { RefreshCw } from "lucide-react";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { buildProductCards, otherProductsSummary, type BiProductCard } from "@/lib/eva/bi-products";
import { callEvaV11Command, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import type { EvaClevelBiByCustomer, EvaClevelBiByProduct } from "@/lib/eva/v11/read-models";

/** O resumo mensal é uma tabela derivada que ninguém recalcula sozinho: acima disso, recalcula ao abrir. */
const BI_STALE_AFTER_MS = 5 * 60_000;

function Stat({ label, value }: { label: string; value: string }) {
  return (
    <div className="min-w-0">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="truncate text-sm font-semibold tabular-nums">{value}</p>
    </div>
  );
}

function ProductCard({ card }: { card: BiProductCard }) {
  if (card.state === "preparacao" || !card.product) {
    return (
      <div data-testid={`bi-produto-${card.code}`}>
        <GlassCard className="flex h-full min-h-[11rem] flex-col justify-between border-dashed p-5">
          <h3 className="text-base font-semibold">{card.name}</h3>
          <div>
            <p className="text-lg font-semibold text-muted-foreground">Em preparação</p>
            <p className="mt-1 text-sm text-muted-foreground">
              Os números aparecem quando houver o primeiro contrato.
            </p>
          </div>
        </GlassCard>
      </div>
    );
  }
  const { product } = card;
  const clientReceived = product.customerVolume?.receivedCents ?? 0;
  return (
    <div data-testid={`bi-produto-${card.code}`}>
      <GlassCard className="h-full space-y-4 p-5">
        <h3 className="text-base font-semibold">{card.name}</h3>
        <div>
          <p className="text-xs text-muted-foreground">Recebido no mês</p>
          <p className="text-2xl font-semibold tabular-nums">
            {formatMoneyCents(product.yattaRevenue?.receivedCents ?? 0)}
          </p>
        </div>
        <div className="grid grid-cols-2 gap-3">
          <Stat label="Clientes" value={String(product.customers ?? 0)} />
          <Stat label="Contratos ativos" value={String(product.activeContracts ?? 0)} />
          <Stat label="Faturado" value={formatMoneyCents(product.yattaRevenue?.billedCents ?? 0)} />
          <Stat label="Em aberto" value={formatMoneyCents(product.yattaRevenue?.openCents ?? 0)} />
        </div>
        {product.usageQuantity ? (
          <p className="text-xs text-muted-foreground">
            {product.usageQuantity} pedido(s) cobrável(is) no mês
          </p>
        ) : null}
        {clientReceived > 0 ? (
          <p className="text-xs text-muted-foreground">
            Os clientes receberam {formatMoneyCents(clientReceived)} dos clientes deles. Esse valor
            não entra na receita da EVA.
          </p>
        ) : null}
      </GlassCard>
    </div>
  );
}

/**
 * Os 3 produtos da EVA lado a lado (MobiMedical, MobiPedidos e FreeMobi). Produto sem
 * contrato, cobrança ou uso mostra "Em preparação", nunca um zero que parece real.
 */
export function ConsolidatedBiPanel({ monthStart }: { monthStart: string }) {
  const [showCustomers, setShowCustomers] = useState(false);
  const queryClient = useQueryClient();
  const byProduct = useEvaV11ReadModel<EvaClevelBiByProduct>({
    name: "eva_clevel_bi_by_product",
    args: { p_month_start: monthStart, p_month_end: monthStart },
  });
  const byCustomer = useEvaV11ReadModel<EvaClevelBiByCustomer>({
    name: "eva_clevel_bi_by_customer",
    args: { p_month_start: monthStart, p_month_end: monthStart, p_product_code: null },
    enabled: showCustomers,
  });
  const refresh = useMutation({
    mutationFn: () => callEvaV11Command("eva_bi_product_monthly_refresh", { p_month: monthStart }),
    onSuccess: () => {
      void queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_clevel_bi_by_product"] });
      void queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_clevel_bi_by_customer"] });
    },
  });

  // Nada no agendador atualiza eva_bi_product_monthly. Sem isto, o painel ficava vazio ("ainda não
  // calculado") enquanto o Cockpit e o DRE já mostravam a venda do mês. Uma vez por mês aberto.
  const autoRefreshedMonth = useRef<string | null>(null);
  const mutateRefresh = refresh.mutate;
  useEffect(() => {
    if (autoRefreshedMonth.current === monthStart) return;
    if (byProduct.isLoading || byProduct.isError || !byProduct.data) return;
    const last = byProduct.data.calculatedAt ? Date.parse(byProduct.data.calculatedAt) : 0;
    if (Number.isFinite(last) && Date.now() - last < BI_STALE_AFTER_MS) return;
    autoRefreshedMonth.current = monthStart;
    mutateRefresh();
  }, [byProduct.data, byProduct.isError, byProduct.isLoading, monthStart, mutateRefresh]);

  const products = byProduct.data?.products ?? [];
  const cards = buildProductCards(products);
  const others = otherProductsSummary(products);
  const customers = byCustomer.data?.customers ?? [];

  return (
    <section aria-labelledby="bi-produtos" className="space-y-3">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-end sm:justify-between">
        <div>
          <h2 id="bi-produtos" className="text-lg font-semibold">
            Produtos
          </h2>
          <p className="text-sm text-muted-foreground">
            Os três produtos da EVA lado a lado
            {byProduct.data?.calculatedAt
              ? `, atualizado em ${new Date(byProduct.data.calculatedAt).toLocaleString("pt-BR")}`
              : ""}
            .
          </p>
        </div>
        <Button
          size="sm"
          variant="outline"
          disabled={refresh.isPending}
          onClick={() => refresh.mutate()}
        >
          <RefreshCw className="mr-1 h-4 w-4" />
          {refresh.isPending ? "Atualizando…" : "Atualizar"}
        </Button>
      </div>

      {refresh.isError ? (
        <p className="text-sm text-destructive">
          Não foi possível atualizar agora. Tente de novo em instantes.
        </p>
      ) : null}

      {byProduct.isLoading ? (
        <p className="py-8 text-center text-sm text-muted-foreground">Carregando…</p>
      ) : byProduct.isError ? (
        <GlassCard className="p-6 text-center text-sm text-muted-foreground">
          Este painel é só do dono da EVA.
        </GlassCard>
      ) : (
        <div className="grid gap-4 md:grid-cols-2 xl:grid-cols-3">
          {cards.map((card) => (
            <ProductCard key={card.code} card={card} />
          ))}
        </div>
      )}

      {others ? (
        <p className="text-xs text-muted-foreground">
          Outros produtos: {formatMoneyCents(others.receivedCents)} recebidos, {others.customers}{" "}
          cliente(s) e {others.activeContracts} contrato(s) ativo(s).
        </p>
      ) : null}

      {!byProduct.isError ? (
        <div className="space-y-3">
          <Button size="sm" variant="ghost" onClick={() => setShowCustomers((value) => !value)}>
            {showCustomers ? "Ocultar clientes" : "Ver por cliente"}
          </Button>
          {showCustomers ? (
            <GlassCard className="overflow-hidden p-0">
              {byCustomer.isLoading ? (
                <p className="px-4 py-8 text-center text-sm text-muted-foreground">Carregando…</p>
              ) : customers.length ? (
                <ul className="divide-y divide-border/60">
                  {customers.map((customer) => (
                    <li
                      key={`${customer.productCode}:${customer.productTenantId ?? "direto"}`}
                      className="flex items-center justify-between gap-3 px-4 py-3"
                    >
                      <div className="min-w-0">
                        <p className="truncate text-sm font-medium">{customer.displayName}</p>
                        <p className="text-xs text-muted-foreground">
                          {customer.activeContracts ?? 0} contrato(s) ativo(s)
                        </p>
                      </div>
                      <p className="shrink-0 text-sm font-semibold tabular-nums">
                        {formatMoneyCents(customer.yattaRevenue?.receivedCents ?? 0)}
                      </p>
                    </li>
                  ))}
                </ul>
              ) : (
                <p className="px-4 py-8 text-center text-sm text-muted-foreground">
                  Nenhum cliente com movimento neste mês.
                </p>
              )}
            </GlassCard>
          ) : null}
        </div>
      ) : null}
    </section>
  );
}
