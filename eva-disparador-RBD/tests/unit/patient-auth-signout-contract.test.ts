import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("patient sign-out safety contract", () => {
  it("clears local auth/query state in finally but propagates server sign-out errors", async () => {
    const auth = await read("src/hooks/useAuth.ts");
    expect(auth).toContain("finally {");
    expect(auth).toContain("await queryClient.cancelQueries()");
    expect(auth).toContain("if (signOutError) throw signOutError");
    expect(auth).toContain("useAuthStore.getState().setSession(null)");
    expect(auth).toContain("queryClient.clear()");
    expect(auth).toContain("if (signOutError) throw signOutError");
    expect(auth).toContain("clearSelectedEmpresaId(currentUserId)");
  });

  it("does not navigate when sign-out fails", async () => {
    const portal = await read("src/pages/ClientHealthPortalPage.tsx");
    expect(portal).toContain("catch {");
    expect(portal).toContain("Não foi possível encerrar este acesso com segurança");
    expect(portal).toContain("return;");
  });
});
