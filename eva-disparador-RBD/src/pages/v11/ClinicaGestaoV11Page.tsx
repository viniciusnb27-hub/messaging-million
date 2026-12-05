import { PageHeader } from "@/components/eva";
import { ClinicOwnerPanel } from "@/components/clinic/ClinicOwnerPanel";
import { ClinicaGestaoResumo } from "@/components/clinic/ClinicaGestaoResumo";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useClinicAdmin } from "@/lib/eva/clinic-admin";
import { buildOwnerActions } from "@/lib/eva/clinic-owner-panel";

/** Visão geral da Gestão da Clínica (aba inicial de /clinica). */
export default function ClinicaGestaoV11Page() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const clinic = useClinicAdmin(empresaId);
  const ownerActions = buildOwnerActions({
    readiness: clinic.readiness.data,
    usage: clinic.usage?.data,
    atencao: clinic.atencao?.data,
    chipsDown: clinic.devices?.data?.down ?? 0,
  });

  return (
    <div className="space-y-6">
      <PageHeader
        title="Clínica"
        description="O uso da clínica no mês e o que precisa da decisão da Diretoria."
      />
      <section id="clinica-topo" data-slot="clinica-topo" aria-label="Resultado da clínica">
        <ClinicaGestaoResumo empresaId={empresaId} />
      </section>
      <ClinicOwnerPanel
        usage={clinic.usage?.data}
        usageError={Boolean(clinic.usage?.isError)}
        actions={ownerActions}
        actionsReady={Boolean(clinic.readiness.data) || clinic.readiness.isError}
      />
    </div>
  );
}
