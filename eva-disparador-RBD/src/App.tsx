import { lazy, Suspense, useEffect, useState, type ReactNode } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { BrowserRouter, Navigate, Route, Routes, useLocation } from "react-router-dom";
import { startFrontSentry } from "@/lib/sentry";
import { installStaleChunkReload } from "@/lib/stale-chunk-reload";
import { DEMO_SCREENS_ENABLED, DEMO_SCREEN_REDIRECTS } from "@/lib/eva/demo-screens";
import { DiretoriaTelaPessoalGuard } from "@/components/eva/DiretoriaTelaPessoalGuard";
// Decisão do dono de 26/10 (item 14): telas escondidas do App levam à tela-mãe.
import { HIDDEN_PLACEHOLDER_WORKSPACES } from "@/lib/eva/v11/hidden-workspaces";
import { Toaster as Sonner } from "@/components/ui/sonner";
import { TooltipProvider } from "@/components/ui/tooltip";
import { ThemeProvider } from "@/components/ThemeProvider";
import { ProtectedRoute } from "@/components/ProtectedRoute";
import { FinanceWorkspaceShell } from "@/components/eva/FinanceWorkspaceShell";
import { CrmWorkspaceShell } from "@/components/eva/CrmWorkspaceShell";
import { QueryRedirect } from "@/components/eva/QueryRedirect";
import { VenderFlagRedirect } from "@/components/eva/vender/VenderFlagRedirect";
import { VENDER_ROUTES } from "@/lib/eva/vender/contract";
import { SystemWorkspaceShell } from "@/components/eva/SystemWorkspaceShell";
import { SellerContextRouteGuard } from "@/components/eva/SellerContextRouteGuard";
import { V11ModuleRouteGuard } from "@/components/eva/V11ModuleRouteGuard";
import { AuthInitializer } from "@/hooks/useAuth";
import { useUserRole } from "@/hooks/useUserRole";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEmpresaDefaultRanking } from "@/hooks/useEmpresaRuntimeContexts";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { ensureSelectedEmpresaId } from "@/lib/empresa-selection";
import { useFranquiaAcessoPorFlag } from "@/hooks/useFranquiaAcessoPorFlag";
import { resolveHomePorPerfil } from "@/lib/eva/menu-por-perfil";
import { getDefaultEvaWorkContext, getStoredEvaWorkContext } from "@/lib/eva/role-surface-registry";
import {
  EVA_OPERATING_DOMAIN_ROUTES,
  EVA_V11_FINANCE_BALANCE_ROUTES,
  EVA_V11_FINANCE_OPERATION_ROUTES,
  EVA_V11_PLANNED_ROUTES,
  VenderInboxShell,
} from "@/lib/eva/v11/planned-routes";
import { useAuthStore } from "@/stores/authStore";
import { SUPERVISOR_ROUTE_DEFINITIONS } from "@/lib/eva/supervisor-routes";
import { isEvaPatientAppPath, isEvaPatientHost } from "@/lib/patient-host";
import { PATIENT_DOCUMENT_TITLE } from "@/lib/document-title";
import { prefetchPatientPortal } from "@/lib/patient-portal-prefetch";
import { PATIENT_PRIVACY_POLICY_PATH } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";
import { rememberChosenPatientPlanFromUrl } from "@/lib/patient-public-plans";

// Portal do paciente: só baixa no host do paciente. A equipe (host da EVA) nunca baixa esse código.
// O App roda dentro de ClientOnly, então não há SSR dessas telas; o fallback é vazio de propósito
// (o mesmo vazio que o ClientOnly já mostra antes de montar), sem piscar spinner da equipe.
// Mesmo valor de PATIENT_ACCOUNT_DELETION_PATH em PatientAccountDeletionPage.tsx (duplicado aqui
// para não puxar a página no pacote inicial).
const PATIENT_ACCOUNT_DELETION_PATH = "/excluir-conta";
const PatientPrivacyPolicyPage = lazy(async () => ({
  default: (await import("@/components/patient/PatientPrivacyPolicy")).PatientPrivacyPolicyPage,
}));
const PatientAccountDeletionPage = lazy(async () => ({
  default: (await import("@/components/patient/PatientAccountDeletionPage"))
    .PatientAccountDeletionPage,
}));
const PatientTermsOfUsePage = lazy(async () => ({
  default: (await import("@/components/patient/PatientTermsOfUse")).PatientTermsOfUsePage,
}));
const PatientPublicPlansPage = lazy(async () => ({
  default: (await import("@/components/patient/PatientPublicPlansPage")).PatientPublicPlansPage,
}));
const PatientNativeShell = lazy(async () => {
  const [{ PatientAuthProvider }, { PatientNativeRoutes }] = await Promise.all([
    import("@/hooks/usePatientAuth"),
    import("@/components/patient/PatientNativeAuth"),
  ]);
  return {
    default: function PatientNativeShell({ legacy }: { legacy: ReactNode }) {
      return (
        <PatientAuthProvider legacy={legacy}>
          <PatientNativeRoutes />
        </PatientAuthProvider>
      );
    },
  };
});

const Login = lazy(() => import("@/pages/Login"));
const ResetPassword = lazy(() => import("@/pages/ResetPassword"));
const ClinicEntryPage = lazy(() => import("@/pages/ClinicEntryPage"));
const Dashboard = lazy(() => import("@/pages/Dashboard"));
const CLevelDashboard = lazy(() => import("@/pages/v11/ExecutiveOverviewV11Page"));
const AgentWizard = lazy(() => import("@/pages/AgentWizard"));
const AtendimentoPage = lazy(() => import("@/pages/v11/AtendimentoPage"));
const CampaignManagerPage = lazy(() => import("@/pages/CampaignManagerPage"));
const SellerSalesV11Page = lazy(() => import("@/pages/v11/SellerSalesV11Page"));
const LeadVaultPage = lazy(() => import("@/pages/LeadVaultPage"));
const InfrastructureControlV11Page = lazy(() => import("@/pages/v11/InfrastructureControlV11Page"));
const SalesChannelsPage = lazy(() => import("@/pages/SalesChannelsPage"));
const BlastDetailPage = lazy(() => import("@/pages/BlastDetailPage"));
const SimulatorPage = lazy(() => import("@/pages/SimulatorPage"));
const PublicSimulatorPage = lazy(() => import("@/pages/PublicSimulatorPage"));
const SettingsPage = lazy(() => import("@/pages/SettingsPage"));
const DevicesPage = lazy(() => import("@/pages/DevicesPage"));
// Integrações → Anúncios. A tela confere o acesso no banco (gestor lê, Diretoria muda); o item
// de menu entra no hub Integrações/Sistema no próximo trem (modules.ts e nav ficam com o trem 23).
const AdsIntegrationsV11Page = lazy(() => import("@/pages/v11/AdsIntegrationsV11Page"));
const GatewaysIntegrationsV11Page = lazy(() => import("@/pages/v11/GatewaysIntegrationsV11Page"));
const ReportsPage = lazy(() => import("@/pages/ReportsPage"));
const EmailPreferencesPage = lazy(() => import("@/pages/EmailPreferencesPage"));
const SharedReportPage = lazy(() => import("@/pages/SharedReportPage"));
const CrmPage = lazy(() => import("@/pages/CrmPage"));
const FinancePage = lazy(() => import("@/pages/FinancePage"));
const AdminUsersPage = lazy(() => import("@/pages/AdminUsersPage"));
const SelectEmpresaPage = lazy(() => import("@/pages/SelectEmpresaPage"));
const MarketplacePage = lazy(() => import("@/pages/MarketplacePage"));
const ClientHealthPortalPage = lazy(() => import("@/pages/ClientHealthPortalPage"));
const NotFound = lazy(() => import("@/pages/NotFound"));
const AppLayout = lazy(async () => ({
  default: (await import("@/components/AppLayout")).AppLayout,
}));

// Padrão para toda tela: dado de 30s não é buscado de novo ao remontar, e falha tenta só uma vez
// (depois disso a tela mostra o erro com "Tentar de novo" em vez de girar).
const queryClient = new QueryClient({
  defaultOptions: { queries: { staleTime: 30_000, retry: 1 } },
});

const RootRedirect = () => {
  const { role, roles, loading } = useUserRole();
  const { empresas, loading: availableEmpresasLoading } = useAvailableEmpresas();
  const ranking = useEmpresaDefaultRanking(empresas);
  const empresasLoading = availableEmpresasLoading || ranking.loading;
  const userId = useAuthStore((state) => state.user?.id);
  const selectedEmpresaId = empresasLoading
    ? null
    : ensureSelectedEmpresaId(
        userId,
        empresas.map((empresa) => empresa.id),
        ranking.rankedIds,
      );
  const runtime = useEvaV11Runtime();
  const franquiaAcesso = useFranquiaAcessoPorFlag(runtime.data);

  if (loading || empresasLoading) return <RouteFallback />;
  if (!selectedEmpresaId) return <Navigate to="/selecionar-operacao" replace />;
  if (role === "client") return <Navigate to="/cliente/saude" replace />;
  if (runtime.isLoading || franquiaAcesso.isLoading) return <RouteFallback />;

  return (
    <Navigate
      to={resolveHomePorPerfil({
        role,
        isCLevel: roles.includes("c_level"),
        context: runtime.data,
        activeContext: getDefaultEvaWorkContext(roles, role, getStoredEvaWorkContext(userId)),
        acesso: franquiaAcesso.data,
      })}
      replace
    />
  );
};

const RouteFallback = () => (
  <div className="flex min-h-48 items-center justify-center" role="status" aria-live="polite">
    <div className="flex items-center gap-3 text-sm text-muted-foreground">
      <span className="h-5 w-5 animate-spin rounded-full border-2 border-primary border-t-transparent" />
      Carregando tela…
    </div>
  </div>
);

/** Keeps already-delivered WhatsApp links working while the clinical entry moves to its own route. */
function LegacyFirstAccessRedirect() {
  const location = useLocation();
  return <Navigate to={`/entrada-clinica${location.search}`} replace />;
}

function AppBrowserRouter({ children }: { children: ReactNode }) {
  const [historyReady, setHistoryReady] = useState(false);

  useEffect(() => {
    installStaleChunkReload();
    if (window.history.state?.idx == null) {
      window.history.replaceState({ ...window.history.state, idx: 0 }, "");
    }
    setHistoryReady(true);
  }, []);

  if (!historyReady) return <RouteFallback />;

  return (
    <BrowserRouter future={{ v7_startTransition: true, v7_relativeSplatPath: true }}>
      {children}
    </BrowserRouter>
  );
}

/**
 * The patient hostname deliberately exposes only the native health surface.
 * This is client-side defense in depth; the Node entry performs the matching
 * Host-header decision before SSR and backend authorization remains decisive.
 */
function PatientHostSurfaceGuard({ children }: { children: ReactNode }) {
  const location = useLocation();
  const isPatientHost = typeof window !== "undefined" && isEvaPatientHost(window.location.host);

  if (!isPatientHost) return <>{children}</>;
  if (location.pathname === "/" || !isEvaPatientAppPath(location.pathname)) {
    return <Navigate to="/cliente/saude" replace />;
  }
  return <>{children}</>;
}

const LegacyApp = () => (
  <QueryClientProvider client={queryClient}>
    <ThemeProvider>
      <TooltipProvider>
        <AuthInitializer />
        <Sonner />
        <AppBrowserRouter>
          <PatientHostSurfaceGuard>
            <Suspense fallback={<RouteFallback />}>
              <Routes>
                <Route path="/login" element={<Login />} />
                <Route path="/reset-password" element={<ResetPassword />} />
                <Route path="/primeiro-acesso" element={<LegacyFirstAccessRedirect />} />
                <Route path="/entrada-clinica" element={<ClinicEntryPage />} />
                <Route path="/email-preferences" element={<EmailPreferencesPage />} />
                <Route path="/reports/shared/:token" element={<SharedReportPage />} />
                <Route path="/simulator/share/:token" element={<PublicSimulatorPage />} />
                <Route
                  path="/cliente/saude"
                  element={
                    <ProtectedRoute>
                      <ClientHealthPortalPage />
                    </ProtectedRoute>
                  }
                />
                <Route
                  path="/selecionar-operacao"
                  element={
                    <ProtectedRoute>
                      <SelectEmpresaPage />
                    </ProtectedRoute>
                  }
                />
                <Route
                  path="/"
                  element={
                    <ProtectedRoute>
                      <RootRedirect />
                    </ProtectedRoute>
                  }
                />
                <Route
                  element={
                    <ProtectedRoute>
                      <AppLayout />
                    </ProtectedRoute>
                  }
                >
                  <Route
                    path="/dashboard"
                    element={
                      <V11ModuleRouteGuard
                        moduleKey="management.home"
                        fallbackPath="/dashboard/operacional"
                      >
                        <CLevelDashboard />
                      </V11ModuleRouteGuard>
                    }
                  />
                  <Route path="/dashboard/operacional" element={<Dashboard />} />
                  <Route
                    path="/sistema/infraestrutura"
                    element={
                      DEMO_SCREENS_ENABLED ? (
                        <InfrastructureControlV11Page />
                      ) : (
                        <Navigate to={DEMO_SCREEN_REDIRECTS["/sistema/infraestrutura"]} replace />
                      )
                    }
                  />
                  <Route
                    path="/eden/*"
                    // Decisão do dono de 26/10 (item 13): o Éden aparece como Manual, não como
                    // sistema. As rotas antigas abrem o capítulo; a infraestrutura segue por trás.
                    element={<Navigate to="/sistema/manual/como-a-eva-e-construida" replace />}
                  />
                  <Route
                    path="/ajuste-ia"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/ajuste-ia"]} replace />}
                  />
                  <Route
                    path="/devices"
                    element={
                      <SystemWorkspaceShell>
                        <DevicesPage />
                      </SystemWorkspaceShell>
                    }
                  />
                  <Route
                    path="/devices/plano"
                    element={
                      <Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/devices/plano"]} replace />
                    }
                  />
                  <Route
                    path="/agents"
                    element={
                      <QueryRedirect to="/fluxos" set={{ aba: "agentes" }} keep={["agente"]} />
                    }
                  />
                  <Route path="/agents/new" element={<AgentWizard />} />
                  <Route path="/agents/:id/edit" element={<AgentWizard />} />
                  <Route path="/agents/:id/simulator" element={<SimulatorPage />} />
                  <Route
                    path="/inbox"
                    element={
                      <VenderInboxShell>
                        <AtendimentoPage />
                      </VenderInboxShell>
                    }
                  />
                  <Route
                    path="/inbox/:conversationId"
                    element={
                      <VenderInboxShell>
                        <AtendimentoPage />
                      </VenderInboxShell>
                    }
                  />
                  <Route
                    path="/crm"
                    element={
                      <CrmWorkspaceShell>
                        <CrmPage />
                      </CrmWorkspaceShell>
                    }
                  />
                  <Route
                    path="/crm/lead-vault"
                    element={
                      DEMO_SCREENS_ENABLED ? (
                        <CrmWorkspaceShell>
                          <LeadVaultPage connectToRuntime />
                        </CrmWorkspaceShell>
                      ) : (
                        <Navigate to={DEMO_SCREEN_REDIRECTS["/crm/lead-vault"]} replace />
                      )
                    }
                  />
                  <Route
                    path="/crm/mobimedical-archive"
                    element={
                      <Navigate
                        to={HIDDEN_PLACEHOLDER_WORKSPACES["/crm/mobimedical-archive"]}
                        replace
                      />
                    }
                  />
                  <Route
                    path="/crm/mobimedical-auth-reconcile"
                    element={
                      <Navigate
                        to={HIDDEN_PLACEHOLDER_WORKSPACES["/crm/mobimedical-auth-reconcile"]}
                        replace
                      />
                    }
                  />
                  <Route
                    path="/crm/vendas"
                    element={
                      <VenderFlagRedirect to={VENDER_ROUTES.sales}>
                        <DiretoriaTelaPessoalGuard path="/crm/vendas">
                          <CrmWorkspaceShell>
                            <SellerSalesV11Page />
                          </CrmWorkspaceShell>
                        </DiretoriaTelaPessoalGuard>
                      </VenderFlagRedirect>
                    }
                  />
                  <Route path="/seller" element={<Navigate to="/crm/meu-dia" replace />} />
                  <Route path="/erp/*" element={<Navigate to="/financeiro" replace />} />
                  <Route
                    path="/financeiro/legado"
                    element={<Navigate to="/financeiro/pessoas" replace />}
                  />
                  <Route
                    path="/financeiro/comissoes"
                    element={<Navigate to="/financeiro/pessoas" replace />}
                  />
                  <Route
                    path="/financeiro"
                    element={
                      <FinanceWorkspaceShell>
                        <FinancePage />
                      </FinanceWorkspaceShell>
                    }
                  />
                  <Route path="/gestao-comercial" element={<Navigate to="/crm" replace />} />
                  <Route
                    path="/campaigns"
                    element={
                      <SellerContextRouteGuard>
                        <CampaignManagerPage />
                      </SellerContextRouteGuard>
                    }
                  />
                  <Route path="/canais-venda" element={<SalesChannelsPage />} />
                  <Route
                    path="/blasts"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/blasts"]} replace />}
                  />
                  <Route
                    path="/blasts/new"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/blasts/new"]} replace />}
                  />
                  <Route path="/blasts/:id" element={<BlastDetailPage />} />
                  <Route
                    path="/transfers"
                    element={<QueryRedirect to="/inbox" set={{ aba: "transferencias" }} />}
                  />
                  <Route
                    path="/appointments"
                    element={
                      <Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/appointments"]} replace />
                    }
                  />
                  <Route
                    path="/prospecting"
                    element={
                      <Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/prospecting"]} replace />
                    }
                  />
                  <Route
                    path="/warmup"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/warmup"]} replace />}
                  />
                  <Route
                    path="/logs"
                    element={<QueryRedirect to="/inbox" set={{ aba: "historico" }} />}
                  />
                  <Route path="/reports" element={<ReportsPage />} />
                  <Route
                    path="/emails"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/emails"]} replace />}
                  />
                  <Route
                    path="/reports/ai"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/reports/ai"]} replace />}
                  />
                  <Route path="/settings" element={<SettingsPage />} />
                  <Route path="/admin/users" element={<AdminUsersPage />} />
                  <Route
                    path="/connect"
                    element={<Navigate to={HIDDEN_PLACEHOLDER_WORKSPACES["/connect"]} replace />}
                  />
                  <Route path="/marketplace" element={<MarketplacePage />} />
                  <Route path="/integracoes/anuncios" element={<AdsIntegrationsV11Page />} />
                  <Route path="/integracoes/gateways" element={<GatewaysIntegrationsV11Page />} />
                  {EVA_V11_FINANCE_OPERATION_ROUTES.map(({ key, path, element }) => (
                    <Route key={key} path={path} element={element} />
                  ))}
                  {EVA_V11_FINANCE_BALANCE_ROUTES.map(({ key, path, element }) => (
                    <Route key={key} path={path} element={element} />
                  ))}
                  {EVA_V11_PLANNED_ROUTES.map(({ moduleKey, path, element }) => (
                    <Route key={moduleKey} path={path} element={element} />
                  ))}
                  {EVA_OPERATING_DOMAIN_ROUTES.map(({ moduleKey, path, element }) => (
                    <Route key={moduleKey} path={path} element={element} />
                  ))}
                  {SUPERVISOR_ROUTE_DEFINITIONS.map(({ surfaceKey, path, element }) => (
                    <Route key={surfaceKey} path={path} element={element} />
                  ))}
                </Route>
                <Route path="*" element={<NotFound />} />
              </Routes>
            </Suspense>
          </PatientHostSurfaceGuard>
        </AppBrowserRouter>
      </TooltipProvider>
    </ThemeProvider>
  </QueryClientProvider>
);

// Sentry do front: sem VITE_SENTRY_DSN e sem a flag eva.observability_sentry não faz nada.
void startFrontSentry();

export default function App() {
  if (typeof window === "undefined" || !isEvaPatientHost(window.location.host))
    return <LegacyApp />;
  // The server head says "EVA" (staff product); the patient never sees that name.
  // Pages with their own title (plans, Minha Saúde) set it on top of this one.
  document.title = PATIENT_DOCUMENT_TITLE;
  // The public policy page never waits for, or depends on, a patient session.
  if (window.location.pathname === PATIENT_PRIVACY_POLICY_PATH)
    return (
      <ThemeProvider>
        <Suspense fallback={null}>
          <PatientPrivacyPolicyPage />
        </Suspense>
      </ThemeProvider>
    );
  if (window.location.pathname === PATIENT_ACCOUNT_DELETION_PATH)
    return (
      <ThemeProvider>
        <Suspense fallback={null}>
          <PatientAccountDeletionPage />
        </Suspense>
      </ThemeProvider>
    );
  if (window.location.pathname === PATIENT_TERMS_OF_USE_PATH)
    return (
      <ThemeProvider>
        <Suspense fallback={null}>
          <PatientTermsOfUsePage />
        </Suspense>
      </ThemeProvider>
    );
  // The public plans page comes before any login and never opens a session.
  if (window.location.pathname === "/" || window.location.pathname === "/planos")
    return (
      <ThemeProvider>
        <Suspense fallback={null}>
          <PatientPublicPlansPage />
        </Suspense>
      </ThemeProvider>
    );
  // /login?cadastro=1&plano=DUAL (also opened in a new tab): keep the plan for the selector.
  rememberChosenPatientPlanFromUrl(window.location.search);
  prefetchPatientPortal(window.location.pathname);
  return (
    <QueryClientProvider client={queryClient}>
      <ThemeProvider>
        <TooltipProvider>
          <Sonner />
          <Suspense fallback={null}>
            <PatientNativeShell legacy={<LegacyApp />} />
          </Suspense>
        </TooltipProvider>
      </ThemeProvider>
    </QueryClientProvider>
  );
}
