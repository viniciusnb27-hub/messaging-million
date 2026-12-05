export function FranchiseShareBasisPendingNotice() {
  return (
    <aside
      role="status"
      className="rounded-xl border border-warning/30 bg-warning/10 px-4 py-3 text-sm text-foreground"
    >
      <p className="font-semibold">Participação de franquia em prévia</p>
      <p className="mt-1 leading-6 text-muted-foreground">
        A participação de 30% é calculada com as referências aprovadas de imposto e de custo LSX por
        vida. O crédito, o fechamento do mês e o repasse continuam pausados até a NF da MobiMedical
        e o custo LSX do período serem conciliados. Os resultados exibidos não representam lucro
        líquido.
      </p>
    </aside>
  );
}
