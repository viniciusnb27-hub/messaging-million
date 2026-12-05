import { Suspense, lazy, type ReactNode } from "react";
import { LoadingState, SectionTabsShell } from "@/components/eva/ds";

const StoresTab = lazy(() => import("@/components/eva/mobipedidos-gestao/StoresTab"));
const StoreDetailPage = lazy(() => import("@/components/eva/mobipedidos-gestao/StoreDetailPage"));
const OnboardingTab = lazy(() => import("@/components/eva/mobipedidos-gestao/OnboardingTab"));
const PendenciesTab = lazy(() => import("@/components/eva/mobipedidos-gestao/PendenciesTab"));
const HealthTab = lazy(() => import("@/components/eva/mobipedidos-gestao/HealthTab"));
const SubscriptionsTab = lazy(() => import("@/components/eva/mobipedidos-gestao/SubscriptionsTab"));

export const MOBIPEDIDOS_GESTAO_TABS = [
  { label: "Visão geral", href: "/mobipedidos", end: true },
  { label: "Implantação", href: "/mobipedidos/implantacao", end: false },
  { label: "Lojas", href: "/mobipedidos/lojas", end: false },
  { label: "Assinaturas", href: "/mobipedidos/assinaturas", end: false },
  { label: "Pendências", href: "/mobipedidos/pendencias", end: false },
  { label: "Saúde", href: "/mobipedidos/saude", end: false },
] as const;

/** Abas da Gestão MobiPedidos; cada aba é uma rota, então o link direto abre a aba certa. */
export function MobiPedidosGestaoShell({ children }: { children: ReactNode }) {
  return (
    <SectionTabsShell tabs={MOBIPEDIDOS_GESTAO_TABS} ariaLabel="Gestão MobiPedidos">
      {children}
    </SectionTabsShell>
  );
}

function TabFallback() {
  return <LoadingState rows={2} label="Carregando a aba" />;
}

export function MobiPedidosStoresRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <StoresTab />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}

export function MobiPedidosStoreDetailRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <StoreDetailPage />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}

export function MobiPedidosOnboardingRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <OnboardingTab />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}

export function MobiPedidosPendenciesRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <PendenciesTab />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}

export function MobiPedidosHealthRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <HealthTab />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}

export function MobiPedidosSubscriptionsRoute() {
  return (
    <MobiPedidosGestaoShell>
      <Suspense fallback={<TabFallback />}>
        <SubscriptionsTab />
      </Suspense>
    </MobiPedidosGestaoShell>
  );
}
