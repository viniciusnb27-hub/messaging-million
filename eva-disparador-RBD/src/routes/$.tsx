import { ClientOnly, createFileRoute } from "@tanstack/react-router";
import { documentTitle } from "@/lib/document-title";
import App from "@/App";

export const Route = createFileRoute("/$")({
  head: () => ({
    meta: [
      { title: documentTitle() },
      {
        name: "description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
    ],
  }),
  component: AgentFlowSpaRoute,
});

// Server-rendered while the app bundle downloads, so a patient on a slow mobile
// network sees that the page is loading instead of a blank screen.
function AppLoadingShell() {
  return (
    <div
      role="status"
      aria-live="polite"
      className="flex min-h-svh items-center justify-center bg-background px-4 text-sm text-muted-foreground"
    >
      Carregando…
    </div>
  );
}

function AgentFlowSpaRoute() {
  return (
    <ClientOnly fallback={<AppLoadingShell />}>
      <App />
    </ClientOnly>
  );
}
