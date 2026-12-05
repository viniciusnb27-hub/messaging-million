import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("single EVA owner context access", () => {
  const migration = read("supabase/migrations/20260907213000_eva_single_owner_context_access.sql");

  it("adds only the audited active owner to active company context", () => {
    expect(migration).toContain("private.eva_is_active_single_owner");
    expect(migration).toContain("private.eva_is_c_level_owner(v_user_id)");
    expect(migration).toContain("or not private.eva_profile_is_active(v_user_id)");
    expect(migration).toContain("empresa.id = p_empresa_id and empresa.active");
    expect(migration).toContain("private.eva_is_member(p_empresa_id, v_user_id)");
  });

  it("preserves administrator access and does not expose an unrestricted browser table query", () => {
    expect(migration).toContain("private.has_role(v_user_id, 'admin'::public.app_role)");
    expect(migration).toContain("public.eva_list_available_empresas()");
    expect(migration).toContain(
      "grant execute on function public.eva_list_available_empresas() to authenticated",
    );
    expect(migration).toContain(
      "revoke all on function public.eva_list_available_empresas() from public, anon",
    );
    expect(migration).toContain(
      "empresa.slug not in ('yatta-comercial', 'yatta-tecnologia-holding-44398548000107')",
    );
  });

  it("uses the restricted RPC for browser discovery", () => {
    const hook = read("src/hooks/useAvailableEmpresas.ts");
    expect(hook).toContain('evaRpc("eva_list_available_empresas")');
    expect(hook).not.toContain('.from("crm_empresa_members")');
  });

  it("routes the two central context gates through the audited predicate without removing effect gates", () => {
    expect(migration).toContain(
      "create or replace function public.eva_my_runtime_context(p_empresa_id uuid)",
    );
    expect(migration).toContain(
      "if not private.eva_can_access_single_eva_context(p_empresa_id, v_user)",
    );
    expect(migration).toContain(
      "create or replace function private.eva_campaign_dispatch_ready(p_campaign_kind text, p_campaign_id uuid)",
    );
    expect(migration).toContain(
      "private.eva_external_effect_allowed_internal(v_effect, v_empresa_id)",
    );
    expect(migration).toContain(
      "private.eva_can_access_single_eva_context(v_empresa_id, v_owner_id)",
    );
  });
});
