import { HeartPulse } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { describeError } from "@/lib/eva/conversation-errors";
import { useClinicAdmin } from "@/lib/eva/clinic-admin";
import {
  READINESS_STEPS,
  REQUEST_STATUS_LABEL,
  buildOwnerActions,
  pendingReadinessSteps,
} from "@/lib/eva/clinic-owner-panel";
import { ClinicOwnerPanel } from "@/components/clinic/ClinicOwnerPanel";
import { NativePatientTermsConfig } from "@/components/clinic/NativePatientTermsConfig";
import { ClinicaGestaoResumo } from "@/components/clinic/ClinicaGestaoResumo";
import { ClinicDependentLinkCard } from "@/components/eva/clinica-gestao/ClinicDependentLinkCard";
import { ClinicEntitlementCard } from "@/components/eva/clinica-gestao/ClinicEntitlementCard";
import { ClinicProviderConfigCard } from "@/components/eva/clinica-gestao/ClinicProviderConfigCard";
import { PatientPrincipalSelfBindingCard } from "@/components/clinic/PatientPrincipalSelfBindingCard";

export default function ClinicAdminWorkspaceV11Page() {
  const runtime = useEvaV11Runtime();
  const clinic = useClinicAdmin(runtime.data?.empresaId);
  const data = clinic.query.data;

  const productId = data?.productId;
  const pendingSteps = pendingReadinessSteps(clinic.readiness.data);
  const ownerActions = buildOwnerActions({
    readiness: clinic.readiness.data,
    usage: clinic.usage?.data,
    atencao: clinic.atencao?.data,
    chipsDown: clinic.devices?.data?.down ?? 0,
  });

  return (
    <div className="space-y-6">
      <div>
        <div className="flex items-center gap-2">
          <HeartPulse className="size-6 text-primary" />
          <h1 className="text-2xl font-semibold tracking-tight">Clínica EVA</h1>
        </div>
        <p className="mt-1 max-w-3xl text-sm text-muted-foreground">
          Gestão da MobiMedical: o uso da clínica no mês, o que precisa da sua decisão e o cadastro
          de titulares, dependentes e direitos de consulta. Cada pessoa é um único cliente; a
          conexão com a clínica pode ser trocada sem mudar o cadastro do cliente.
        </p>
      </div>

      {/* Topo da clínica (frente 45-1): resultado, funil, franquias. */}
      <section id="clinica-topo" data-slot="clinica-topo" aria-label="Resultado da clínica">
        <ClinicaGestaoResumo empresaId={runtime.data?.empresaId} />
      </section>

      {clinic.query.error ? (
        <GlassCard className="p-5 text-sm text-destructive">
          {describeError(
            clinic.query.error,
            "Não foi possível carregar a clínica. Confira se você tem acesso a esta empresa e atualize a página.",
          )}
        </GlassCard>
      ) : null}

      <div className="grid gap-4 md:grid-cols-4">
        <GlassCard className="p-4">
          <p className="text-xs text-muted-foreground">Produto</p>
          <p className="mt-2 font-semibold">{data?.product?.name ?? "MobiMedical"}</p>
        </GlassCard>
        <GlassCard className="p-4">
          <p className="text-xs text-muted-foreground">Titulares e dependentes</p>
          <p className="mt-2 text-2xl font-semibold">{data?.relationships?.length ?? 0}</p>
        </GlassCard>
        <GlassCard className="p-4">
          <p className="text-xs text-muted-foreground">Direitos</p>
          <p className="mt-2 text-2xl font-semibold">{data?.entitlements?.length ?? 0}</p>
        </GlassCard>
        <GlassCard className="p-4">
          <p className="text-xs text-muted-foreground">Pedidos de consulta</p>
          <p className="mt-2 text-2xl font-semibold">{data?.requests?.length ?? 0}</p>
        </GlassCard>
      </div>

      <ClinicOwnerPanel
        usage={clinic.usage?.data}
        usageError={Boolean(clinic.usage?.isError)}
        actions={ownerActions}
        actionsReady={Boolean(clinic.readiness.data) || clinic.readiness.isError}
      />

      <GlassCard className="p-5">
        <details open={pendingSteps.length > 0} className="space-y-3">
          <summary className="cursor-pointer font-semibold">
            Integração com a clínica:{" "}
            {clinic.readiness.isError
              ? "não verificada"
              : !clinic.readiness.data
                ? "aguardando verificação"
                : pendingSteps.length === 0
                  ? "OK"
                  : `${pendingSteps.length} ${pendingSteps.length === 1 ? "pendência" : "pendências"}`}
          </summary>
          <div className="flex items-center justify-between gap-3">
            <p className="text-xs text-muted-foreground">
              Somente leitura. Esta verificação não cria consultas, pacientes ou cobranças e não
              comprova o ciclo de venda.
            </p>
            <Button
              variant="outline"
              disabled={!runtime.data?.empresaId || clinic.readiness.isFetching}
              onClick={() => void clinic.readiness.refetch()}
            >
              {clinic.readiness.isFetching ? "Verificando…" : "Verificar novamente"}
            </Button>
          </div>
          {clinic.readiness.isError ? (
            <p role="alert" className="text-sm text-destructive">
              Prontidão não verificada. Confira o acesso e tente novamente.
            </p>
          ) : clinic.readiness.data ? (
            <dl className="grid gap-3 text-sm sm:grid-cols-2 lg:grid-cols-3">
              {READINESS_STEPS.map((step) => (
                <div key={step.key}>
                  <dt className="text-muted-foreground">{step.label}</dt>
                  <dd>{step.ready(clinic.readiness.data!) ? "Verificado" : "Pendente"}</dd>
                </div>
              ))}
            </dl>
          ) : (
            <p className="text-sm text-muted-foreground">Aguardando verificação.</p>
          )}
        </details>
      </GlassCard>

      <GlassCard className="space-y-3 p-5">
        <div className="flex items-center justify-between gap-3">
          <h2 className="font-semibold">Acesso dos pacientes</h2>
          <Button
            variant="outline"
            disabled={clinic.onboarding?.isFetching}
            onClick={() => void clinic.onboarding?.refetch()}
          >
            Conferir cadastros
          </Button>
        </div>
        {clinic.onboarding?.data ? (
          <dl className="grid gap-3 text-sm sm:grid-cols-3">
            <div>
              <dt>Contas vinculadas ao cliente</dt>
              <dd>{clinic.onboarding.data.authLinkedClients}</dd>
            </div>
            <div>
              <dt>Vínculos verificados no atendimento</dt>
              <dd>{clinic.onboarding.data.verifiedProviderBindings}</dd>
            </div>
            <div>
              <dt>Identidades compatíveis com o atendimento</dt>
              <dd>{clinic.onboarding.data.identityReadyClients}</dd>
            </div>
          </dl>
        ) : (
          <p className="text-sm text-muted-foreground">
            {clinic.onboarding?.isError
              ? "Não foi possível conferir os vínculos. Tente novamente."
              : "Aguardando conferência dos cadastros."}
          </p>
        )}
        <p className="text-sm text-muted-foreground">
          Localize o cliente no CRM e confira sua identidade e conta autenticada. O vínculo com o
          serviço de atendimento exige verificação própria; configurar o provedor ou registrar um
          benefício não conclui essa etapa.
        </p>
        <Button asChild variant="outline">
          <a href="/crm">Abrir clientes no CRM</a>
        </Button>
        <p className="text-xs text-muted-foreground">
          Esta tela consulta vínculos existentes. A associação segura entre conta e cliente e a
          comprovação do cadastro no provedor ainda precisam ser concluídas pelo fluxo autorizado.
        </p>
      </GlassCard>

      {runtime.data?.ownerCLevel &&
      runtime.data.capabilities.some(
        (capability) => capability === "org.manage" || capability === "*",
      ) &&
      runtime.data.empresaId ? (
        <PatientPrincipalSelfBindingCard empresaId={runtime.data.empresaId} />
      ) : null}

      {runtime.data?.empresaId && productId ? (
        <NativePatientTermsConfig empresaId={runtime.data.empresaId} productId={productId} />
      ) : null}

      <div className="grid gap-5 xl:grid-cols-3">
        <ClinicDependentLinkCard productId={productId} mutation={clinic.upsertRelationship} />
        <ClinicEntitlementCard productId={productId} mutation={clinic.upsertEntitlement} />
        <ClinicProviderConfigCard productId={productId} mutation={clinic.configureProvider} />
      </div>

      <GlassCard className="overflow-hidden p-0">
        <div className="border-b border-border/70 px-5 py-4">
          <h2 className="font-semibold">Fila de consultas</h2>
        </div>
        <div className="divide-y divide-border/60">
          {data?.requests?.length ? (
            data.requests.map((request) => (
              <div
                key={request.id}
                className="grid gap-3 px-5 py-4 md:grid-cols-[minmax(0,1fr)_auto]"
              >
                <div>
                  <p className="text-sm font-medium">{request.requested_specialty}</p>
                  <p className="mt-1 text-xs text-muted-foreground">
                    {request.requested_date} {request.requested_time} · paciente{" "}
                    {String(request.beneficiary_client_id).slice(0, 8)}…
                  </p>
                </div>
                <StatusBadge
                  tone={
                    request.status === "CONFIRMED"
                      ? "success"
                      : request.status === "UNKNOWN"
                        ? "warning"
                        : "info"
                  }
                >
                  {REQUEST_STATUS_LABEL[request.status] ?? "Em andamento"}
                </StatusBadge>
              </div>
            ))
          ) : (
            <div className="p-8 text-center text-sm text-muted-foreground">
              Nenhum pedido de consulta.
            </div>
          )}
        </div>
      </GlassCard>
    </div>
  );
}
