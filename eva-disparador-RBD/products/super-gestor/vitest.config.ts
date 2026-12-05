import { configDefaults, defineConfig } from "vitest/config";

export default defineConfig({
  test: {
    // dist/ guarda a saída do `tsc -p` de alguns pacotes; os testes rodam do
    // código-fonte, nunca do JavaScript gerado.
    exclude: [...configDefaults.exclude, "**/dist/**", "**/tests/e2e/**"],
  },
});
