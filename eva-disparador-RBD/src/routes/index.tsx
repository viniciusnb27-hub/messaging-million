import { ClientOnly, createFileRoute } from "@tanstack/react-router";
import { documentTitle } from "@/lib/document-title";
import App from "@/App";

export const Route = createFileRoute("/")({
  head: () => ({
    meta: [
      { title: documentTitle() },
      {
        name: "description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
      { property: "og:title", content: documentTitle() },
      {
        property: "og:description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
      { property: "og:type", content: "website" },
      { name: "twitter:card", content: "summary" },
      { name: "twitter:title", content: documentTitle() },
      {
        name: "twitter:description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
    ],
  }),
  component: Index,
});

function Index() {
  return (
    <ClientOnly fallback={null}>
      <App />
    </ClientOnly>
  );
}
