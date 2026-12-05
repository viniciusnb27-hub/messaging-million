import { Link } from "react-router-dom";
import { ArrowRight } from "lucide-react";
import { GlassCard } from "@/components/eva";
import { LsxReferenceList } from "@/components/eva/LsxReferenceEditor";

/** Caminho do ajuste da referência LSX (Integrações → LSX, o cartão do fornecedor). */
export const LSX_REFERENCE_EDIT_PATH = "/integracoes?i=lsx";

/** Só leitura (Financeiro e produto MobiMedical). A edição fica em Integrações → LSX. */
export function LsxReferenceReadOnly({ empresaId }: { empresaId?: string | null }) {
  return (
    <GlassCard className="space-y-3 p-5 sm:p-6">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="font-semibold">Referência LSX por vida</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            Custo por vida usado nos 30% da franquia. O mínimo mensal da LSX é custo da MobiMedical.
          </p>
        </div>
        <Link
          to={LSX_REFERENCE_EDIT_PATH}
          className="inline-flex items-center gap-1 text-sm font-medium text-primary hover:underline"
        >
          Ajustar em Integrações → LSX
          <ArrowRight className="h-4 w-4" aria-hidden="true" />
        </Link>
      </div>
      <LsxReferenceList
        empresaId={empresaId}
        emptyMessage={
          <p className="text-sm text-warning">
            Nenhuma referência aprovada: a participação das franquias fica bloqueada. Aprove em
            Integrações → LSX.
          </p>
        }
      />
    </GlassCard>
  );
}
