import { Suspense, lazy, type ReactNode } from "react";
import { LoadingState, SectionTabsShell } from "@/components/eva/ds";

const PendenciesTab = lazy(() => import("@/components/eva/clinica-gestao/PendenciesTab"));
const PatientsTab = lazy(() => import("@/components/eva/clinica-gestao/PatientsTab"));
const ConsultationsTab = lazy(() => import("@/components/eva/clinica-gestao/ConsultationsTab"));
const LsxTab = lazy(() => import("@/components/eva/clinica-gestao/LsxTab"));
const SettingsTab = lazy(() => import("@/components/eva/clinica-gestao/SettingsTab"));

export const CLINICA_GESTAO_TABS = [
  { label: "Visão geral", href: "/clinica", end: true },
  { label: "Pendências", href: "/clinica/pendencias", end: false },
  { label: "Pacientes", href: "/clinica/pacientes", end: false },
  { label: "Consultas", href: "/clinica/consultas", end: false },
  { label: "Integração LSX", href: "/clinica/lsx", end: false },
  { label: "Ajustes", href: "/clinica/ajustes", end: false },
] as const;

/** Abas da Gestão da Clínica; cada aba é uma rota, então o link direto abre a aba certa. */
export function ClinicaGestaoShell({ children }: { children: ReactNode }) {
  return (
    <SectionTabsShell tabs={CLINICA_GESTAO_TABS} ariaLabel="Gestão da Clínica">
      {children}
    </SectionTabsShell>
  );
}

function TabFallback() {
  return <LoadingState rows={2} label="Carregando a aba" />;
}

export function ClinicaPendenciesRoute() {
  return (
    <ClinicaGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <PendenciesTab />
      </Suspense>
    </ClinicaGestaoShell>
  );
}

export function ClinicaPatientsRoute() {
  return (
    <ClinicaGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <PatientsTab />
      </Suspense>
    </ClinicaGestaoShell>
  );
}

export function ClinicaConsultationsRoute() {
  return (
    <ClinicaGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <ConsultationsTab />
      </Suspense>
    </ClinicaGestaoShell>
  );
}

export function ClinicaLsxRoute() {
  return (
    <ClinicaGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <LsxTab />
      </Suspense>
    </ClinicaGestaoShell>
  );
}

export function ClinicaSettingsRoute() {
  return (
    <ClinicaGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <SettingsTab />
      </Suspense>
    </ClinicaGestaoShell>
  );
}
