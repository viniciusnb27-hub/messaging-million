import { ErrorDataState, LoadingState } from "@/components/eva/ds";
import { EmptyState, PageHeader } from "@/components/eva/primitives";
import { ClinicCourtesyImportBatch } from "@/components/eva/ClinicCourtesyImportBatch";
import { NativePatientTermsConfig } from "@/components/clinic/NativePatientTermsConfig";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { useClinicAdmin } from "@/lib/eva/clinic-admin";
import { ClinicDependentLinkCard } from "./ClinicDependentLinkCard";
import { ClinicEntitlementCard } from "./ClinicEntitlementCard";
import { ClinicProviderConfigCard } from "./ClinicProviderConfigCard";

export default function SettingsTab() {
  const runtime = useEvaV11Runtime();
  const empresaId = runtime.data?.empresaId;
  const clinic = useClinicAdmin(empresaId);
  const productId = clinic.query.data?.productId;

  let body: React.ReactNode;
  if (runtime.isLoading || (Boolean(empresaId) && clinic.query.isLoading)) {
    body = <LoadingState rows={3} label="Carregando os ajustes da Clínica" />;
  } else if (!empresaId) {
    body = (
      <EmptyState
        title="Nenhuma empresa selecionada"
        description="Escolha uma empresa para ajustar a Clínica."
      />
    );
  } else if (clinic.query.isError) {
    body = <ErrorDataState onRetry={() => void clinic.query.refetch()} />;
  } else {
    body = (
      <div className="space-y-6">
        {productId ? (
          <NativePatientTermsConfig empresaId={empresaId} productId={productId} />
        ) : null}
        <div className="grid gap-5 xl:grid-cols-3">
          <ClinicDependentLinkCard productId={productId} mutation={clinic.upsertRelationship} />
          <ClinicEntitlementCard productId={productId} mutation={clinic.upsertEntitlement} />
          <ClinicProviderConfigCard productId={productId} mutation={clinic.configureProvider} />
        </div>
        <ClinicCourtesyImportBatch empresaId={empresaId} />
      </div>
    );
  }

  return (
    <div className="space-y-6">
      <PageHeader
        eyebrow="Gestão da Clínica"
        title="Ajustes"
        description="Vínculo de dependente, benefício, conexão com a clínica, termos e cortesia dos pacientes importados."
      />
      {body}
    </div>
  );
}
