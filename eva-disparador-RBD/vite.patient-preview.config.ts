import { defineConfig } from "vite";
import react from "@vitejs/plugin-react";
import tailwindcss from "@tailwindcss/vite";
import path from "node:path";
const base = process.cwd();
export default defineConfig({
  root: path.join(base, "tests/fixtures/patient-portal"),
  publicDir: path.join(base, "public"),
  plugins: [react(), tailwindcss()],
  resolve: {
    alias: [
      {
        find: "@/lib/patient-account-settings",
        replacement: path.join(base, "tests/fixtures/patient-portal/account-settings.ts"),
      },
      {
        find: "@/hooks/useAuth",
        replacement: path.join(base, "tests/fixtures/patient-portal/auth.ts"),
      },
      {
        find: "@/integrations/supabase/client",
        replacement: path.join(base, "tests/fixtures/patient-portal/supabase.ts"),
      },
      {
        find: "@/lib/eva/operating-core",
        replacement: path.join(base, "tests/fixtures/patient-portal/product.ts"),
      },
      { find: "@", replacement: path.join(base, "src") },
    ],
  },
  // 4188 by default (another preview may hold 4187); PATIENT_PREVIEW_PORT overrides it.
  server: {
    host: "127.0.0.1",
    port: Number(process.env.PATIENT_PREVIEW_PORT ?? 4188),
    strictPort: true,
    fs: { allow: [base] },
  },
});
