import { FranchiseSellerCommissionCard } from "@/components/eva/FranchiseSellerCommissionCard";
import { ComissaoPrevistaCard, DescontosCard } from "@/components/eva/FranquiaUnidadePanels";
import { useRevendaWorkspace } from "@/lib/eva/revenda-client";

/**
 * Comissão dos vendedores dentro do Financeiro da unidade (flag eva.franquia_telas_unificadas).
 * Só os blocos que a tela Comissão tinha e o Financeiro não: o extrato da participação e o aviso
 * de base já estão no Financeiro, então não se repetem aqui.
 */
export function FranquiaComissaoBlocos({
  empresaId,
  unitId,
  periodMonth,
}: {
  empresaId: string | null;
  unitId: string;
  periodMonth: string;
}) {
  const workspace = useRevendaWorkspace(empresaId, unitId);
  const leads = (workspace.data?.leads ?? []).map((lead) => ({ id: lead.id, name: lead.name }));
  return (
    <div className="space-y-4" data-testid="franquia-comissao-no-financeiro">
      <FranchiseSellerCommissionCard
        empresaId={empresaId}
        businessUnitId={unitId}
        periodMonth={periodMonth}
      />
      <ComissaoPrevistaCard empresaId={empresaId} unitId={unitId} />
      <DescontosCard empresaId={empresaId} unitId={unitId} leads={leads} podeDecidir />
    </div>
  );
}
