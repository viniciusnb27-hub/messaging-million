import { useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatMoneyCents } from "@/lib/eva/v11/format";

type ManualFine = {
  collectionId: string;
  contractNumber?: string | null;
  customerName?: string | null;
  amountCents: number;
  rounds: number;
  lastDueDate: string;
};

type ManualFines = { items?: ManualFine[]; totalCents?: number };

function dateBR(value: string) {
  const [year, month, day] = value.split("-");
  return day && month && year ? `${day}/${month}/${year}` : value;
}

/**
 * Cancellation fines the automatic collection gave up on (3 rounds, migration
 * 20261023110500): the finance team charges them by hand. Hidden when empty
 * or when the user cannot read finance.
 */
export function ContractFinesManualCollectionNotice({ empresaId }: { empresaId?: string }) {
  const fines = useEvaV11ReadModel<ManualFines>({
    name: "eva_finance_contract_fines_manual_collection",
    args: empresaId ? { p_empresa_id: empresaId } : {},
    enabled: Boolean(empresaId),
    refetchInterval: 60_000,
  });
  const items = fines.data?.items ?? [];
  if (!items.length) return null;
  return (
    <aside
      role="status"
      className="rounded-xl border border-warning/30 bg-warning/10 px-4 py-3 text-sm text-foreground"
    >
      <p className="font-semibold">
        {items.length === 1
          ? "1 multa de cancelamento para cobrar manualmente"
          : `${items.length} multas de cancelamento para cobrar manualmente`}{" "}
        ({formatMoneyCents(fines.data?.totalCents ?? 0)})
      </p>
      <p className="mt-1 leading-6 text-muted-foreground">
        A cobrança automática tentou e o cliente não pagou. Entre em contato e combine o pagamento;
        quando a parcela for paga, o aviso sai sozinho.
      </p>
      <ul className="mt-2 space-y-1">
        {items.map((fine) => (
          <li key={fine.collectionId} className="flex flex-wrap justify-between gap-2">
            <span>
              {fine.customerName ?? "Cliente"}
              {fine.contractNumber ? ` · contrato ${fine.contractNumber}` : ""}
            </span>
            <span className="text-muted-foreground">
              {formatMoneyCents(fine.amountCents)} · venceu em {dateBR(fine.lastDueDate)} ·{" "}
              {fine.rounds} {fine.rounds === 1 ? "tentativa" : "tentativas"}
            </span>
          </li>
        ))}
      </ul>
    </aside>
  );
}
