import { QueryClient } from "@tanstack/react-query";
import { documentTitle } from "@/lib/document-title";
import {
  ClientOnly,
  HeadContent,
  Outlet,
  Scripts,
  createRootRouteWithContext,
  useRouter,
  type ErrorComponentProps,
} from "@tanstack/react-router";
import { type ReactNode } from "react";
import App from "@/App";
import { ErrorState } from "@/components/eva";
import { captureFrontError } from "@/lib/sentry";
import { handleStaleChunkError } from "@/lib/stale-chunk-reload";
import { EVA_PATIENT_HOST_META, configuredPatientHost } from "../lib/patient-host";

import appCss from "../styles.css?url";

function NotFoundComponent() {
  return (
    <ClientOnly
      fallback={
        <div className="flex min-h-svh items-center justify-center bg-background px-4 py-8">
          <div className="w-full max-w-3xl">
            <ErrorState
              code="404"
              title="Página não encontrada"
              description="A rota solicitada não existe ou foi movida. Use o início para voltar ao painel EVA."
              actions={[{ label: "Ir para o início", href: "/" }]}
            />
          </div>
        </div>
      }
    >
      <App />
    </ClientOnly>
  );
}

export function ErrorComponent({ error, reset }: ErrorComponentProps) {
  // Arquivo da versão anterior sumiu no deploy: recarrega para pegar a versão nova.
  handleStaleChunkError(error);
  console.error(error);
  captureFrontError(error);
  const router = useRouter();

  return (
    <div className="flex min-h-svh items-center justify-center bg-background px-4 py-8">
      <div className="w-full max-w-3xl">
        <ErrorState
          code="500"
          title="Esta página não carregou"
          description="Algo falhou no carregamento da interface. Você pode tentar novamente ou voltar ao início."
          actions={[
            {
              label: "Tentar novamente",
              onClick: () => {
                router.invalidate();
                reset();
              },
            },
            { label: "Ir para o início", href: "/" },
          ]}
        />
      </div>
    </div>
  );
}

export const Route = createRootRouteWithContext<{ queryClient: QueryClient }>()({
  head: () => ({
    meta: [
      { charSet: "utf-8" },
      {
        name: "viewport",
        content:
          "width=device-width, initial-scale=1, viewport-fit=cover, interactive-widget=resizes-content",
      },
      { name: "theme-color", content: "#f8fafc" },
      { name: "color-scheme", content: "light dark" },
      // Runtime patient host (EVA_PATIENT_HOST) for the browser bundle; public, not a secret.
      { name: EVA_PATIENT_HOST_META, content: configuredPatientHost() },
      { title: documentTitle() },
      {
        name: "description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
      { name: "author", content: "EVA" },
      { property: "og:title", content: documentTitle() },
      {
        property: "og:description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
      { property: "og:type", content: "website" },
      { property: "og:image", content: "/brand/eva/logo-eva-blue.png" },
      { property: "og:image:alt", content: "EVA — Ecossistema de Vendas Autônomas" },
      { name: "twitter:card", content: "summary_large_image" },
      { name: "twitter:title", content: documentTitle() },
      {
        name: "twitter:description",
        content:
          "Gerencie agentes de IA, conversas, campanhas, dispositivos e agendamentos em um só lugar.",
      },
      { name: "twitter:image", content: "/brand/eva/logo-eva-blue.png" },
    ],
    links: [
      {
        rel: "preload",
        href: "/fonts/montserrat/montserrat-latin-wght.woff2",
        as: "font",
        type: "font/woff2",
        crossOrigin: "anonymous",
      },
      {
        rel: "stylesheet",
        href: appCss,
      },
      {
        rel: "icon",
        href: "/brand/eva/favicon.png",
        type: "image/png",
      },
      {
        rel: "apple-touch-icon",
        href: "/brand/eva/favicon.png",
      },
    ],
  }),
  shellComponent: RootShell,
  component: RootComponent,
  notFoundComponent: NotFoundComponent,
  errorComponent: ErrorComponent,
});

// Aplica o tema antes do primeiro paint: escolha salva (eva-theme-v3) ou, sem escolha, o sistema.
const THEME_BOOT_SCRIPT = `(function(){try{var t=localStorage.getItem("eva-theme-v3");if(t!=="dark"&&t!=="light"){t=window.matchMedia("(prefers-color-scheme: dark)").matches?"dark":"light"}var r=document.documentElement;r.classList.remove("light","dark");r.classList.add(t);r.style.colorScheme=t}catch(e){}})();`;

function RootShell({ children }: { children: ReactNode }) {
  return (
    <html lang="pt-BR" className="light" suppressHydrationWarning>
      <head>
        <script dangerouslySetInnerHTML={{ __html: THEME_BOOT_SCRIPT }} />
        <HeadContent />
      </head>
      <body className="eva-aurora bg-background text-foreground antialiased">
        {children}
        <Scripts />
      </body>
    </html>
  );
}

function RootComponent() {
  return <Outlet />;
}
