import { PageHeader } from "@/components/eva";
import { ActionHistoryCard } from "@/components/eva/SellerToolsPanels";
import { V11ReadModelEmpty, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";

/** "Quem fez o quê" para a Diretoria: o cartão da F12, que some sozinho com a flag da F12 desligada. */
export default function DiretoriaHistoricoAcoesV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!empresaId) {
    return <V11ReadModelEmpty description="Nenhuma empresa está selecionada para este acesso." />;
  }
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        title="Quem fez o quê"
        description="Últimas ações nos clientes: o que cada vendedor e a Eva fizeram. Só para consulta."
      />
      <ActionHistoryCard empresaId={empresaId} />
    </div>
  );
}
