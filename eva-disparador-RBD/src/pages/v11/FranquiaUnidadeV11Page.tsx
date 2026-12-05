import { PageHeader, StatusBadge } from "@/components/eva";
import {
  ComissaoPrevistaCard,
  DescontosCard,
  EquipeMetasCard,
} from "@/components/eva/FranquiaUnidadePanels";
import {
  V11ReadModelEmpty,
  V11ReadModelError,
  V11ReadModelLoading,
} from "@/components/eva/V11ReadModelState";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { usePainelUnidade } from "@/lib/eva/franquia-unidade-client";

/**
 * Painel da unidade para quem é supervisor ou vendedor da franquia mas NÃO tem o papel global
 * franchise_manager (e por isso não abre /franquia). Quem manda é a RPC `eva_franquia_painel_unidade`:
 * supervisor vê a unidade toda, vendedor só a própria linha.
 */
export default function FranquiaUnidadeV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId ?? null;
  const painel = usePainelUnidade(empresaId, null);

  if (runtime.isLoading || painel.isLoading) return <V11ReadModelLoading />;
  if (painel.isError || !painel.data) {
    return (
      <V11ReadModelError
        message="Não foi possível abrir a sua unidade agora."
        onRetry={() => void painel.refetch()}
      />
    );
  }
  const dados = painel.data;
  if (!dados.enabled) {
    return (
      <V11ReadModelEmpty
        title="Minha unidade"
        description="O painel da unidade ainda não foi liberado para a sua empresa."
      />
    );
  }
  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow={dados.unidade}
        title="Minha unidade"
        description="Equipe, metas e comissão prevista da sua franquia."
        actions={
          <StatusBadge tone="info">
            {dados.escopo === "supervisor" ? "Supervisor" : "Vendedor"}
          </StatusBadge>
        }
      />
      <EquipeMetasCard painel={dados} />
      <ComissaoPrevistaCard empresaId={empresaId} unitId={dados.businessUnitId ?? null} />
      <DescontosCard
        empresaId={empresaId}
        unitId={dados.businessUnitId ?? null}
        podeDecidir={dados.escopo === "supervisor" || dados.escopo === "clevel"}
      />
    </div>
  );
}
