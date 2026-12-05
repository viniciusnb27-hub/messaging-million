import { Copy } from "lucide-react";
import { Link } from "react-router-dom";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { useEvaLeadDuplicateDismiss, useEvaLeadDuplicates } from "@/lib/eva/operating-core";

const MATCH_LABELS: Record<string, string> = { phone: "Mesmo telefone", cpf: "Mesmo CPF" };

/** Possíveis cadastros repetidos do cliente. A mescla é feita pela Diretoria; aqui só se confere ou descarta. */
export function LeadDuplicatesCard({
  empresaId,
  leadId,
}: {
  empresaId?: string | null;
  leadId?: string | null;
}) {
  const duplicates = useEvaLeadDuplicates(empresaId, leadId);
  const dismiss = useEvaLeadDuplicateDismiss(empresaId);
  const items = duplicates.data ?? [];
  if (!items.length) return null;
  return (
    <GlassCard className="p-5">
      <div className="flex items-center gap-2">
        <Copy className="size-4 text-primary" />
        <h2 className="font-semibold">Possíveis cadastros repetidos</h2>
      </div>
      <div className="mt-3 space-y-2">
        {items.map((item) => {
          const other = item.leadA.id === leadId ? item.leadB : item.leadA;
          return (
            <div
              key={item.id}
              className="flex flex-wrap items-center justify-between gap-2 rounded-xl border border-border/70 p-3"
            >
              <div className="min-w-0">
                <Link
                  to={`/crm/clientes/${other.id}`}
                  className="text-sm font-medium underline-offset-2 hover:underline"
                >
                  {other.name}
                </Link>
                <div className="mt-1">
                  <StatusBadge tone="warning">{MATCH_LABELS[item.matchKind]}</StatusBadge>
                </div>
              </div>
              <Button
                variant="outline"
                size="sm"
                className="min-h-11"
                disabled={dismiss.isPending}
                onClick={() => dismiss.mutate(item.id)}
              >
                Não é a mesma pessoa
              </Button>
            </div>
          );
        })}
      </div>
    </GlassCard>
  );
}
