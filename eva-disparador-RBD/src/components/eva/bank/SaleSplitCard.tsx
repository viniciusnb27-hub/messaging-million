import { useQuery } from "@tanstack/react-query";
import { GlassCard } from "@/components/eva/primitives";
import { fetchSaleSplitMonth } from "@/lib/eva/bank";
import { formatMoneyCents } from "@/lib/eva/v11/format";

/**
 * Divisão do recebido no mês (flag eva.bank_payouts). Só registro: não move dinheiro.
 * Quem pode ler é decidido no banco; sem permissão, a leitura falha e o cartão some.
 */
export function SaleSplitCard({ empresaId }: { empresaId: string }) {
  const split = useQuery({
    queryKey: ["eva-sale-split-month", empresaId],
    queryFn: () => fetchSaleSplitMonth(empresaId),
    retry: false,
  });
  const data = split.data;
  if (split.isError || !data?.enabled) return null;

  const parts = [
    { label: "Imposto", cents: data.taxCents },
    { label: "LSX", cents: data.lsxCents },
    { label: "Vendedores", cents: data.sellerCents },
    { label: "Franquias, já sem a comissão", cents: data.franchiseNetCents },
    { label: "Yatta", cents: data.yattaCents },
  ];

  return (
    <GlassCard className="p-5 md:p-6">
      <h2 className="text-lg font-semibold">Divisão do recebido no mês</h2>
      <p className="text-sm text-muted-foreground">
        {formatMoneyCents(data.grossCents)} em {data.count} pagamento(s) de venda de franquia. Usa
        as referências de imposto e LSX. A parte da franquia segue travada até a conciliação.
      </p>
      <dl className="mt-3 divide-y divide-border/60">
        {parts.map((part) => (
          <div key={part.label} className="flex items-center justify-between gap-4 py-2 text-sm">
            <dt className="text-muted-foreground">{part.label}</dt>
            <dd className={part.cents < 0 ? "font-medium text-destructive" : "font-medium"}>
              {formatMoneyCents(part.cents)}
            </dd>
          </div>
        ))}
      </dl>
    </GlassCard>
  );
}
