import { lazy } from "react";
import { Navigate } from "react-router-dom";
import { SupervisorRouteGuard } from "@/components/eva/SupervisorRouteGuard";
import { SupervisorWorkspaceShell } from "@/components/eva/SupervisorWorkspaceShell";

const loadSupervisorPages = () => import("@/pages/v11/SupervisorWorkspaceV11Pages");
const SupervisorOverviewV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorOverviewV11Page })),
);
const SupervisorWorkV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorWorkV11Page })),
);
const SupervisorTeamV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorTeamV11Page })),
);
const SupervisorCustomersV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorCustomersV11Page })),
);
const SupervisorSalesV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorSalesV11Page })),
);
const SupervisorResultsV11Page = lazy(() =>
  loadSupervisorPages().then((pages) => ({ default: pages.SupervisorResultsV11Page })),
);

export const SUPERVISOR_ROUTE_DEFINITIONS = [
  {
    surfaceKey: "supervisor.home",
    path: "/supervisao",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.home">
        <SupervisorWorkspaceShell>
          <SupervisorOverviewV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
  {
    surfaceKey: "supervisor.work",
    path: "/supervisao/trabalho",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.work" routePath="/supervisao/trabalho">
        <SupervisorWorkspaceShell>
          <SupervisorWorkV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
  {
    surfaceKey: "supervisor.team",
    path: "/supervisao/equipe",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.team" routePath="/supervisao/equipe">
        <SupervisorWorkspaceShell>
          <SupervisorTeamV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
  {
    surfaceKey: "supervisor.customers",
    path: "/supervisao/clientes",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.customers">
        <SupervisorWorkspaceShell>
          <SupervisorCustomersV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
  {
    surfaceKey: "supervisor.sales",
    path: "/supervisao/vendas",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.sales">
        <SupervisorWorkspaceShell>
          <SupervisorSalesV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
  {
    surfaceKey: "supervisor.academy",
    path: "/supervisao/academy",
    // O link antigo abre a Academy nativa (módulo V11 /academy), sem tela de bloqueio.
    element: <Navigate to="/academy" replace />,
  },
  {
    surfaceKey: "supervisor.results",
    path: "/supervisao/resultados",
    element: (
      <SupervisorRouteGuard surfaceKey="supervisor.results">
        <SupervisorWorkspaceShell>
          <SupervisorResultsV11Page />
        </SupervisorWorkspaceShell>
      </SupervisorRouteGuard>
    ),
  },
] as const;
