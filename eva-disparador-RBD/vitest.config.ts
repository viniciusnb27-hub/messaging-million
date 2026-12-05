import path from "node:path";
import { fileURLToPath } from "node:url";
import { configDefaults, defineConfig } from "vitest/config";

const rootDir = path.dirname(fileURLToPath(import.meta.url));

export default defineConfig({
  resolve: {
    alias: {
      "@": path.join(rootDir, "src"),
      // O vitest não baixa URL: quem importa a Stark, mesmo sem usar, resolve neste substituto.
      "https://esm.sh/@noble/curves@2.0.1/secp256k1.js": path.join(
        rootDir,
        "tests/unit/helpers/stark-noble-shim.ts",
      ),
    },
  },
  test: {
    setupFiles: ["./tests/setup.ts"],
    exclude: [...configDefaults.exclude],
    // Booting jsdom costs ~1.7 s per file, so only component tests (.tsx) get a
    // DOM. A .ts test that needs one opts in with `// @vitest-environment jsdom`.
    projects: [
      {
        extends: true,
        test: {
          name: "node",
          environment: "node",
          include: ["tests/unit/**/*.test.ts"],
        },
      },
      {
        extends: true,
        test: {
          name: "jsdom",
          environment: "jsdom",
          include: ["tests/unit/**/*.test.tsx"],
        },
      },
    ],
    coverage: {
      provider: "v8",
      reporter: ["text", "html", "lcov"],
      include: ["src/lib/**/*.ts", "src/lib/**/*.tsx", "supabase/functions/_shared/**/*.ts"],
      exclude: ["**/*.d.ts"],
    },
  },
});
