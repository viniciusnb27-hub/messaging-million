import { StatusBadge } from "@/components/eva/primitives";
import { CLIENT_STATUS_LABEL, CLIENT_STATUS_TONE, isClientStatus } from "./client-status";

/**
 * Selo do status do cliente, montado sobre o StatusBadge do primitives. Valor desconhecido ou
 * vazio (por exemplo lead ainda sem plano) aparece como "Sem status", nunca quebra a tela.
 */
export function ClientStatusBadge({
  status,
  className,
}: {
  status?: string | null;
  className?: string;
}) {
  if (!isClientStatus(status)) {
    return (
      <StatusBadge tone="neutral" className={className}>
        Sem status
      </StatusBadge>
    );
  }
  return (
    <StatusBadge tone={CLIENT_STATUS_TONE[status]} className={className}>
      {CLIENT_STATUS_LABEL[status]}
    </StatusBadge>
  );
}
