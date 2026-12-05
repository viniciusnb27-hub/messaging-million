import { defineConfig } from "@playwright/test";

// Matriz de entrada contra um endereço que já está no ar: homologação (EVA_MATRIZ_ALVO=homolog) ou o
// smoke de produção sem login (EVA_MATRIZ_ALVO=producao). Não sobe servidor e não é o config do CI
// (o do CI é playwright.config.ts, com rede isolada e Supabase sintético).
//   EVA_MATRIZ_ALVO=producao EVA_MATRIZ_BASE_URL=https://crm.yattatecnologia.com \
//     pnpm exec playwright test -c playwright.matriz.config.ts smoke-producao
//   EVA_MATRIZ_ALVO=homolog EVA_MATRIZ_BASE_URL=https://crm-homolog.yattatecnologia.com \
//   EVA_MATRIZ_SENHA_HOMOLOG=... pnpm exec playwright test -c playwright.matriz.config.ts homolog
// O seletor de alvo (tests/e2e/matriz/alvo.ts) recusa qualquer outro endereço.
export default defineConfig({
  testDir: "./tests/e2e/matriz",
  testMatch: /(smoke-producao|homolog)\.spec\.ts/,
  fullyParallel: true,
  workers: 2,
  retries: 1,
  timeout: 90_000,
  reporter: [
    ["list"],
    ["json", { outputFile: process.env.EVA_MATRIZ_RELATORIO ?? "test-results/matriz.json" }],
  ],
  use: { serviceWorkers: "block", trace: "retain-on-failure" },
  projects: [
    {
      name: "mobile-375",
      use: { browserName: "chromium", viewport: { width: 375, height: 812 }, isMobile: false },
    },
    {
      name: "desktop-1440",
      use: { browserName: "chromium", viewport: { width: 1440, height: 900 } },
    },
  ],
});
