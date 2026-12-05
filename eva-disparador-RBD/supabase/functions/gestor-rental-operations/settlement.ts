// Resposta do acerto final da locação (close-rental).
//
// command_rental_close (202610170018) cancela as parcelas de caução emitidas e
// não pagas e avisa para cancelar a cobrança no gateway. Desde a migration
// 202610170022 a cobrança Asaas dessas parcelas é cancelada automaticamente
// (gatilho na parcela -> evento CHARGE_CANCELLATION_REQUESTED no outbox ->
// gestor-outbox-worker -> cancelAsaasCharge). O aviso passa a dizer isso.
// Cobrança MANUAL não tem gateway externo: nada a cancelar fora do Flow.

const DEPOSIT_WARNING =
  /^(\d+) parcela\(s\) de caução emitida\(s\) e não paga\(s\) foram canceladas; cancele a cobrança no gateway\.$/;

export function depositCancellationNotice(count: string): string {
  return (
    `${count} parcela(s) de caução emitida(s) e não paga(s) foram canceladas; ` +
    "a cobrança no Asaas é cancelada automaticamente. Cobrança manual não tem gateway externo a cancelar."
  );
}

export function withGatewayCancellationNotice(result: unknown): unknown {
  if (!result || typeof result !== "object" || Array.isArray(result)) return result;
  const record = result as Record<string, unknown>;
  if (!Array.isArray(record.warnings)) return result;
  return {
    ...record,
    warnings: record.warnings.map((warning) => {
      const match = typeof warning === "string" ? DEPOSIT_WARNING.exec(warning) : null;
      return match ? depositCancellationNotice(match[1]) : warning;
    }),
  };
}
