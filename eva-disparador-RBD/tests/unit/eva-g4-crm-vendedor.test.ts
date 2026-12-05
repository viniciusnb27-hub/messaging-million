import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import {
  CUSTOMER_COCKPIT_PAGE_SIZE,
  customerCockpitCursorFilter,
  customerCockpitScope,
  describeCustomerCockpitError,
  nextCustomerCockpitCursor,
} from "@/lib/eva/customer-cockpit-query";

const read = (path: string) => readFileSync(path, "utf8");
const runtime = (roles: string[], capabilities: string[] = [], ownerCLevel = false) => ({
  userId: "user-1",
  roles,
  capabilities,
  ownerCLevel,
});

describe("VEN-07/VEN-08: carteira de /crm/clientes", () => {
  it("o vendedor lê só a própria carteira; gestão e Diretoria leem a empresa", () => {
    expect(customerCockpitScope(runtime(["seller"]))).toEqual({ ownOnly: true, userId: "user-1" });
    expect(customerCockpitScope(runtime(["seller", "supervisor"]))).toEqual({ ownOnly: false });
    expect(customerCockpitScope(runtime(["c_level"]))).toEqual({ ownOnly: false });
    expect(customerCockpitScope(runtime(["seller"], ["*"]))).toEqual({ ownOnly: false });
    expect(customerCockpitScope(runtime(["seller"], [], true))).toEqual({ ownOnly: false });
    expect(customerCockpitScope(null)).toEqual({ ownOnly: false });
  });

  it("pagina por cursor (updated_at, id), sem contagem exata", () => {
    expect(
      customerCockpitCursorFilter({ updatedAt: "2026-10-25T10:00:00.5+00:00", id: "abc" }),
    ).toBe(
      'updated_at.lt."2026-10-25T10:00:00.5+00:00",and(updated_at.eq."2026-10-25T10:00:00.5+00:00",id.lt.abc)',
    );
    const page = Array.from({ length: CUSTOMER_COCKPIT_PAGE_SIZE }, (_, index) => ({
      id: `id-${index}`,
      updated_at: `2026-10-25T10:00:${String(index % 60).padStart(2, "0")}Z`,
    }));
    expect(nextCustomerCockpitCursor(page)).toEqual({
      id: `id-${CUSTOMER_COCKPIT_PAGE_SIZE - 1}`,
      updatedAt: page[CUSTOMER_COCKPIT_PAGE_SIZE - 1].updated_at,
    });
    expect(nextCustomerCockpitCursor(page.slice(0, 3))).toBeNull();

    // A consulta da carteira fica no componente compartilhado (Painéis); a página passa o escopo.
    const pageSource = read("src/pages/v11/CustomersCockpitV11Page.tsx");
    const querySource = read("src/components/eva/LeadOwnershipPortfolio.tsx");
    for (const source of [pageSource, querySource]) {
      expect(source).not.toContain(".limit(250)");
      expect(source).not.toMatch(/count:\s*["']exact["']/);
    }
    expect(pageSource).toContain("ownOnlyUserId: scope.ownOnly ? scope.userId : null");
    expect(querySource).toContain('request.eq("assigned_seller_id", ownOnlyUserId)');
    expect(querySource).toContain(".limit(CUSTOMER_COCKPIT_PAGE_SIZE)");
  });

  it("mostra erro em português, não o texto cru do PostgREST", () => {
    expect(
      describeCustomerCockpitError({
        code: "57014",
        message: "canceling statement due to statement timeout",
      }),
    ).toBe("A carteira demorou demais para carregar. Tente de novo em instantes.");
    expect(describeCustomerCockpitError({ code: "42501", message: "permission denied" })).toBe(
      "Você não tem acesso a esta carteira.",
    );
    expect(describeCustomerCockpitError({ message: 'column "x" does not exist' })).toBe(
      "Não foi possível carregar os clientes.",
    );
  });

  it("o índice da carteira paginada vem por migration aditiva", () => {
    const migration = read("supabase/migrations/20261026190300_eva_crm_leads_indice_carteira.sql");
    expect(migration).toContain(
      "create index if not exists crm_leads_empresa_updated_id_idx\n  on public.crm_leads (empresa_id, updated_at desc, id desc);",
    );
  });
});

describe("VEN-04/GES-11: lead qualificado é oportunidade aberta", () => {
  it("as funções do vendedor tratam 'qualified' como aberto", () => {
    const migration = read(
      "supabase/migrations/20261026190000_eva_vendedor_leads_qualificados.sql",
    );
    for (const fn of [
      "eva_seller_workspace_summary",
      "eva_seller_action_queue",
      "eva_seller_set_opportunity_value",
      "eva_seller_stage_options",
      "eva_seller_set_stage",
    ]) {
      expect(migration).toContain(`create or replace function public.${fn}(`);
    }
    const body = migration.slice(migration.indexOf("begin;"));
    expect(body).not.toMatch(/lifecycle_status\s*=\s*'active'/);
    expect(body.match(/lifecycle_status in \('active','qualified'\)/g)).toHaveLength(6);
  });
});

describe("GES-04: supervisão com a meta real", () => {
  it("a meta vem das metas mensais gravadas, sem cota nem comissão", () => {
    const migration = read("supabase/migrations/20261026190100_eva_supervisao_meta_real.sql");
    expect(migration).toContain("from private.eva_revenda_seller_goals goal");
    expect(migration).not.toMatch(/'targetCents',\s*0/);
    expect(migration).not.toMatch(/'attainmentPercent',\s*0,/);
    const body = migration.slice(migration.indexOf("begin;"));
    expect(body).not.toContain("eva_sales_quotas");
    expect(body).not.toContain("eva_sales_commission_entitlements");
    expect(read("src/pages/v11/SupervisorWorkspaceV11Pages.tsx")).toContain('"Sem meta"');
  });
});

describe("VEN-05: o vendedor do lead responde a conversa", () => {
  it("assumir, enviar e devolver aceitam o vendedor do lead, sempre dentro da empresa", () => {
    const migration = read("supabase/migrations/20261026190200_eva_vendedor_envio_conversa.sql");
    expect(migration.match(/private\.crm_has_empresa_access\(/g)?.length).toBeGreaterThanOrEqual(3);
    expect(migration.match(/private\.eva_conversation_lead_seller\(/g)?.length).toBe(5);
    expect(migration).toContain(
      "revoke all on function private.eva_conversation_lead_seller(uuid, uuid, uuid) from public, anon, authenticated;",
    );
    expect(migration).not.toMatch(/create or replace function private\.user_can_access_device/);
    expect(migration).not.toMatch(/\bpolicy\b/i);
  });
});

describe("GES-01: Empresa → Usuários por empresa", () => {
  const edge = read("supabase/functions/admin-create-user/index.ts");

  it("Super Admin segue global; os demais só com org.manage na empresa, checado como o chamador", () => {
    expect(edge).toContain('item.role === "admin"');
    expect(edge).toContain('callerClient.rpc(\n        "eva_company_users_manage_allowed"');
    expect(edge).not.toContain('admin.rpc("eva_company_users_manage_allowed"');
    expect(edge).toContain('.from("crm_empresa_members")');
    expect(edge).toContain("Somente o Super Admin altera contas da Diretoria");
    expect(edge).toMatch(
      /const companyManagedRoles: ManagedRole\[\] = \[\s*"seller",\s*"supervisor",\s*"sales_manager",\s*"franchise_manager",\s*\];/,
    );
  });

  it("a tela manda a empresa e mostra o erro em português", () => {
    const page = read("src/pages/AdminUsersPage.tsx");
    expect(page).toContain("body: { ...body, empresaId }");
    expect(page).toContain("context.json()");
    expect(page).not.toContain("Falha ao administrar usuarios.");
  });

  it("a trava é DEFINER justificada, só sobre o próprio chamador, e não abre para anon", () => {
    const migration = read("supabase/migrations/20261026190400_eva_empresa_usuarios_gestao.sql");
    expect(migration).toContain("security definer\nset search_path = ''");
    expect(migration).not.toMatch(/p_user/);
    expect(migration).toContain(
      "private.eva_has_capability(p_empresa_id, 'org.manage', auth.uid())",
    );
    expect(migration).toContain(
      "revoke all on function public.eva_company_users_manage_allowed(uuid) from public, anon, service_role;",
    );
  });
});
