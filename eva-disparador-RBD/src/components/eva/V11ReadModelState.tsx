import type { ReactNode } from "react";
import { EmptyDataState, ErrorDataState, LoadingState } from "@/components/eva/ds/States";

/**
 * Nomes antigos dos estados de leitura da v11. A implementação vive em
 * `components/eva/ds/States.tsx` (design system v11); aqui só ficam os apelidos
 * que as telas já importam, para não existirem duas cópias do mesmo componente.
 */
export function V11ReadModelLoading() {
  return <LoadingState />;
}

export function V11ReadModelError({
  message,
  onRetry,
}: {
  message?: string;
  onRetry?: () => void;
}) {
  return <ErrorDataState message={message} onRetry={onRetry} />;
}

export function V11ReadModelEmpty({
  title = "Sem dados para o período",
  description,
  action,
}: {
  title?: string;
  description: string;
  action?: ReactNode;
}) {
  return <EmptyDataState title={title} description={description} action={action} />;
}
