import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("direct EVA device authentication", () => {
  it("keeps device registration on a Supabase session plus an active EVA profile", async () => {
    const register = await readProjectFile("supabase/functions/device-register/index.ts");

    expect(register).toContain("async function requireDirectEvaDeviceUser");
    expect(register).toContain("createUserClient(request)");
    expect(register).toContain("client.auth.getUser()");
    expect(register).toContain('.from("profiles")');
    expect(register).toContain('.eq("active", true)');
    expect(register).toContain("central_user_id.eq.${data.user.id}");
    expect(register).not.toContain("SUPABASE_SERVICE_ROLE_KEY");
    expect(register).toContain("requireDirectEvaDeviceUser(request)");
    expect(register).not.toContain("requireUser(request)");
  });
});
