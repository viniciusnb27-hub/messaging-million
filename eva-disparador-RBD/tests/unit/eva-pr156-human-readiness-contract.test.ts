import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { getEvaPreservedTools } from "@/lib/eva/navigation-migration";
import { EVA_V11_MODULES } from "@/lib/eva/v11/modules";

const read = (path: string) => readFileSync(resolve(process.cwd(), path), "utf8");

describe("PR156 human-readiness contracts", () => {
  it("keeps the legacy menu fully mapped into canonical EVA OS hubs", () => {
    const migration = read("src/lib/eva/navigation-migration.ts");
    const legacy = [
      "/dashboard",
      "/crm",
      "/financeiro",
      "/inbox",
      "/canais-venda",
      "/campaigns",
      "/emails",
      "/transfers",
      "/appointments",
      "/prospecting",
      "/reports",
      "/settings",
      "/marketplace",
      "/admin/users",
      "/blasts",
    ];
    for (const path of legacy) expect(migration).toContain(`legacyPath: "${path}"`);
  });

  it("does not expand historical seller or supervisor discovery while reorganizing tools", () => {
    const sellerCustomerTools = getEvaPreservedTools("customers", "seller").map(
      (tool) => tool.legacyPath,
    );
    const sellerOperationTools = getEvaPreservedTools("operations", "seller").map(
      (tool) => tool.legacyPath,
    );
    expect(sellerCustomerTools).toEqual(["/crm"]);
    expect(sellerOperationTools).toContain("/inbox");
    expect(sellerOperationTools).not.toContain("/blasts");
    expect(sellerCustomerTools).not.toContain("/campaigns");
    expect(sellerCustomerTools).not.toContain("/prospecting");
    const supervisorCustomerTools = getEvaPreservedTools("customers", "supervisor").map(
      (tool) => tool.legacyPath,
    );
    expect(supervisorCustomerTools).toEqual(["/crm"]);
    expect(getEvaPreservedTools("finance", "supervisor").map((tool) => tool.legacyPath)).toContain(
      "/financeiro",
    );
  });

  it("keeps client compatibility limited to the historical inbox/appointments/transfers set", () => {
    const operations = getEvaPreservedTools("operations", "client")
      .map((tool) => tool.legacyPath)
      .sort();
    // Agendamentos foi escondida pelo dono (26/10): a rota leva ao CRM.
    expect(operations).toEqual(["/inbox", "/transfers"].sort());
    expect(getEvaPreservedTools("customers", "client")).toEqual([]);
    expect(getEvaPreservedTools("automation", "client")).toEqual([]);
  });

  it("keeps one global hub navigation; Eden is a Manual chapter, not a menu item", () => {
    const sidebar = read("src/components/AppSidebar.tsx");
    const nav = read("src/components/eva/nav.ts");
    expect(sidebar).not.toContain("V11SidebarModules");
    expect(sidebar).toContain("isExecutive ? contextualItems : contextualItems.slice(0, 5)");
    expect(nav).not.toContain('href: "/eden"');
    for (const path of [
      "/trabalho",
      "/crm/clientes",
      "/operacao",
      "/produtos",
      "/pessoas",
      "/financeiro",
      "/fluxos",
    ])
      expect(nav).toContain(`href: "${path}"`);
  });

  it("gives every registered V11 module an explicit implementation instead of scaffold fallback", () => {
    const routes = read("src/lib/eva/v11/planned-routes.tsx");
    const genericModules = EVA_V11_MODULES.filter(
      (module) =>
        ![
          "academy",
          "academy.admin",
          "mobipedidos.gestao",
          "clinic.admin",
          "products.instances",
        ].includes(module.key),
    );
    for (const module of genericModules) {
      expect(routes, `missing explicit implementation for ${module.key}`).toMatch(
        new RegExp(`\\[\\s*"${module.key}"\\s*,`),
      );
    }
    expect(routes).toContain('moduleKey: "academy"');
    expect(routes).toContain('path: "/academy"');
    expect(routes).toContain("<AcademyNativeV11Page />");
    expect(routes).toContain('moduleKey: "academy.admin"');
    expect(routes).toContain('path: "/gestao/academy"');
    expect(routes).toContain('<V11ModuleRouteGuard moduleKey="academy.admin">');
    // A administração mora em Produtos → Academy (F2); /gestao/academy só redireciona (com a mesma guarda).
    expect(routes).toContain('<Navigate to="/produtos/academy?ajuste=academy" replace />');
  });

  it("keeps each governed product deep link in the Product Registry authority", () => {
    const routes = read("src/lib/eva/v11/planned-routes.tsx");
    for (const [path, code] of [
      ["/produtos/mobimedical", "MOBIMEDICAL"],
      ["/produtos/mobipedidos", "MOBIPEDIDOS"],
      ["/produtos/cruzeiro-life", "CRUZEIRO_LIFE"],
      ["/produtos/freemobi", "FREEMOBI"],
      ["/produtos/academy", "ACADEMY"],
    ]) {
      expect(routes).toContain(`path: "${path}"`);
      expect(routes).toContain(`<ProductOperatingSystemV11Page productCode="${code}" />`);
    }
  });

  it("keeps the old Cardápio Digital link as a redirect to MobiPedidos", () => {
    const routes = read("src/lib/eva/v11/planned-routes.tsx");
    expect(routes).toContain('path: "/produtos/cardapio"');
    expect(routes).toContain('<Navigate to="/produtos/mobipedidos" replace />');
    expect(routes).not.toContain('productCode="CARDAPIO_DIGITAL"');
  });

  it("absorbs the legacy integrations deep link into the universal control plane", () => {
    const routes = read("src/lib/eva/v11/planned-routes.tsx");
    expect(routes).toContain('["admin.integrations", <Navigate to="/integracoes" replace />]');
  });

  it("sends the old Eden routes to the Manual chapter (owner decision 26/10)", () => {
    const app = read("src/App.tsx");
    expect(app).toContain('path="/eden/*"');
    expect(app).toContain('<Navigate to="/sistema/manual/como-a-eva-e-construida" replace />');
  });

  it("closes the native Academy learner path in the same Supabase session", () => {
    const hook = read("src/lib/eva/academy.ts");
    const page = read("src/pages/v11/AcademyNativeV11Page.tsx");
    const snapshot = read("supabase/migrations/20260818191860_eva_academy_learning_snapshot.sql");
    expect(snapshot).toContain("'modules',v_modules");
    expect(snapshot).toContain("'lessons',v_lessons");
    expect(snapshot).toContain("'progress',v_progress");
    expect(snapshot).toContain(
      "grant execute on function public.eva_academy_snapshot(uuid) to authenticated",
    );
    expect(hook).toContain('"eva_academy_complete_lesson"');
    expect(hook).toContain("completeLesson");
    expect(page).toContain("data?.modules");
    expect(page).toContain("data?.lessons");
    expect(page).toContain("progressByLesson");
    expect(page).toContain("academy.completeLesson.mutate");
    expect(page).not.toContain("academy-sso-handoff");
  });

  it("does not fake Orchestra runtime observability", () => {
    const orchestra = read("src/pages/v11/OrchestraV11Page.tsx");
    const api = read("src/lib/eva/v11/api.ts");
    expect(orchestra).toContain("Planejado — sem execução");
    expect(api).toContain('surface: "integrations" | "orchestra"');
    expect(api).not.toContain("orchestrator_trace");
  });
});
