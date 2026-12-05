import tailwindcss from "@tailwindcss/vite";
import { tanstackStart } from "@tanstack/react-start/plugin/vite";
import viteReact from "@vitejs/plugin-react";
import { nitro } from "nitro/vite";
import { defineConfig, loadEnv, type PluginOption } from "vite";
import tsConfigPaths from "vite-tsconfig-paths";

// The MCP routes are intentionally owned by EVA because production TLS is
// terminated upstream and OAuth discovery must advertise the public HTTPS
// origin. The generator refuses user-owned routes, so do not run it during
// Vite startup; the committed route tree and manifest remain the source of
// truth for development and CI.

// Separa bibliotecas pesadas e estáveis do pacote da aplicação: o navegador as guarda em cache entre
// deploys e telas que não as usam não pagam por elas. Só o bundle do cliente; o SSR fica como está.
// Libs só usadas por telas lazy (recharts, jspdf, xlsx, html2canvas, @xyflow) já viram chunks próprios;
// forçar @xyflow num chunk manual fez o pacote inicial importá-lo (medido: +180 kB eager), então fica de fora.
// Vite normaliza os ids para "/", inclusive no Windows.
const MARKDOWN_PACKAGES = new Set([
  "react-markdown",
  "unified",
  "bail",
  "trough",
  "devlop",
  "zwitch",
  "ccount",
  "is-plain-obj",
  "decode-named-character-reference",
  "property-information",
  "space-separated-tokens",
  "comma-separated-tokens",
  "trim-lines",
  "html-url-attributes",
  "markdown-table",
  "longest-streak",
  "inline-style-parser",
]);
const MARKDOWN_PREFIXES = [
  "remark-",
  "rehype-",
  "micromark",
  "mdast-",
  "hast-",
  "unist-",
  "vfile",
  "character-entities",
  "style-to-",
];

function packageNameOf(id: string): string | undefined {
  const marker = "/node_modules/";
  const at = id.lastIndexOf(marker);
  if (at === -1) return undefined;
  const parts = id.slice(at + marker.length).split("/");
  return parts[0].startsWith("@") ? `${parts[0]}/${parts[1]}` : parts[0];
}

function clientManualChunks(id: string): string | undefined {
  const pkg = packageNameOf(id);
  if (!pkg) return undefined;
  if (pkg === "react" || pkg === "react-dom" || pkg === "scheduler") return "vendor-react";
  if (pkg.startsWith("@supabase/")) return "vendor-supabase";
  if (MARKDOWN_PACKAGES.has(pkg) || MARKDOWN_PREFIXES.some((prefix) => pkg.startsWith(prefix)))
    return "vendor-markdown";
  return undefined;
}

export default defineConfig(({ command, mode }) => {
  const isDevBuild = command === "build" && mode === "development";

  // Inline every VITE_* variable at build time, in the client and SSR bundles.
  const envDefine = Object.fromEntries(
    Object.entries(loadEnv(mode, process.cwd(), "VITE_")).map(([key, value]) => [
      `import.meta.env.${key}`,
      JSON.stringify(value),
    ]),
  );

  // Order matters: tanstackStart must come before nitro and viteReact.
  const plugins: PluginOption[] = [
    tailwindcss(),
    tsConfigPaths({ projects: ["./tsconfig.json"] }),
    tanstackStart({
      importProtection: {
        behavior: "error",
        client: {
          files: ["**/server/**"],
          specifiers: ["server-only"],
        },
      },
      // Redirect TanStack Start's bundled server entry to src/server.ts (our SSR error wrapper).
      // nitro/vite builds from this
      server: { entry: "server" },
    }),
    // Nitro only packages the production server (.output/server/index.mjs).
    command === "build" && nitro({ preset: "node-server" }),
    viteReact(),
  ];

  return {
    define: envDefine,
    // Client-scoped so React DevTools gets the dev react-dom; a global NODE_ENV
    // flip would emit jsxDEV, which the react-server SSR runtime can't resolve.
    ...(isDevBuild ? { esbuild: { keepNames: true } } : {}),
    environments: {
      client: {
        ...(isDevBuild
          ? { define: { "process.env.NODE_ENV": JSON.stringify("development") } }
          : {}),
        ...(command === "build"
          ? { build: { rollupOptions: { output: { manualChunks: clientManualChunks } } } }
          : {}),
      },
    },
    // Use Lightning CSS in dev too, so dev matches the build's CSS pipeline.
    css: { transformer: "lightningcss" },
    resolve: {
      alias: {
        "@": `${process.cwd()}/src`,
      },
      dedupe: [
        "react",
        "react-dom",
        "react/jsx-runtime",
        "react/jsx-dev-runtime",
        "@tanstack/react-query",
        "@tanstack/query-core",
      ],
    },
    // Pre-bundle React core only; @tanstack/react-start would pull its
    // node:async_hooks server entry into the client bundle and crash hydration.
    optimizeDeps: {
      include: [
        "react",
        "react-dom",
        "react-dom/client",
        "react/jsx-runtime",
        "react/jsx-dev-runtime",
      ],
      ignoreOutdatedRequests: true,
    },
    server: {
      host: "::",
      port: 8080,
      watch: {
        awaitWriteFinish: { stabilityThreshold: 1000, pollInterval: 100 },
      },
    },
    plugins,
  };
});
