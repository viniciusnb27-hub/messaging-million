import type { ReactNode } from "react";
import { PageHeader } from "@/components/eva/primitives";

/**
 * Cabeçalho padrão das telas da Diretoria: eyebrow fixo, título, descrição
 * curta, ações à direita (empilham no celular) e metadados em selos.
 */
export function DirectoriaPageHeader({
  title,
  description,
  actions,
  meta,
  eyebrow = "Diretoria",
}: {
  title: string;
  description?: string;
  actions?: ReactNode;
  meta?: Array<{
    label: string;
    value: string;
    tone?: "neutral" | "info" | "success" | "warning" | "danger";
  }>;
  eyebrow?: string;
}) {
  return (
    <PageHeader
      eyebrow={eyebrow}
      title={title}
      description={description}
      actions={actions}
      meta={meta}
    />
  );
}
