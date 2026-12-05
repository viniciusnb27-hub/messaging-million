#!/usr/bin/env node
import { readFileSync } from "node:fs";

const read = (path) => readFileSync(path, "utf8");
const app = read("src/App.tsx");
const nav = read("src/components/eva/nav.ts");
const sidebar = read("src/components/AppSidebar.tsx");
const migration = read("src/lib/eva/navigation-migration.ts");

const legacyRoutes = [
  "/dashboard",
  "/ajuste-ia",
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
  "/devices",
  "/agents",
  "/blasts",
  "/warmup",
  "/logs",
];

const canonicalHubs = [
  "/cockpit",
  "/trabalho",
  "/crm/clientes",
  "/operacao",
  "/produtos",
  "/pessoas",
  "/financeiro",
  "/agentes/factory",
  "/eden",
];

function fail(code, detail) {
  console.error(`${code}:${detail}`);
  process.exit(2);
}

for (const path of legacyRoutes) {
  if (!app.includes(`path=\"${path}\"`) && !app.includes(`path=\"${path}/*\"`)) {
    fail("NO_GO_NAV_LEGACY_ROUTE_DROPPED", path);
  }
  if (!migration.includes(`legacyPath: \"${path}\"`)) {
    fail("NO_GO_NAV_LEGACY_TOOL_UNMAPPED", path);
  }
}

for (const path of canonicalHubs) {
  if (!nav.includes(`href: \"${path}\"`)) fail("NO_GO_NAV_CANONICAL_HUB_MISSING", path);
}

if (!app.includes('path="/eden/*"')) fail("NO_GO_NAV_EDEN_ROUTE_MISSING", "/eden/*");
if (!nav.includes('title: "Éden"') || !nav.includes('href: "/eden"'))
  fail("NO_GO_NAV_EDEN_MENU_MISSING", "/eden");
// The newer C-Level overlay consolidates Éden inside the "Sistema EVA" hub. The
// deep route remains protected and reachable, without restoring a competing
// seventh executive rail item from the superseded navigation model.
if (
  !sidebar.includes('"/eden"') ||
  !sidebar.includes("isExecutive ? contextualItems : contextualItems.slice(0, 5)")
)
  fail("NO_GO_NAV_EDEN_NOT_REACHABLE_FOR_EXECUTIVE", "/eden");
if (sidebar.includes("V11SidebarModules"))
  fail("NO_GO_NAV_DUPLICATE_V11_SIDEBAR_AUTHORITY", "V11SidebarModules");

const forbiddenGlobalLegacyLabels = [
  "Dashboard",
  "Ajusta EVA",
  "CRM",
  "ERP",
  "Inbox",
  "Canais de Venda",
  "Campanhas",
  "E-mails",
  "Transferidos",
  "Agendamentos",
  "Prospecção",
  "Relatórios",
  "Configurações",
  "Marketplace · Em desenvolvimento",
  "Gestão de usuários",
];
for (const label of forbiddenGlobalLegacyLabels) {
  if (nav.includes(`title: \"${label}\"`)) fail("NO_GO_NAV_LEGACY_GLOBAL_AUTHORITY_PRESENT", label);
}

const hubAssignments = new Map();
for (const match of migration.matchAll(/legacyPath:\s*"([^"]+)"[\s\S]*?hub:\s*"([^"]+)"/g)) {
  if (hubAssignments.has(match[1])) fail("NO_GO_NAV_DUPLICATE_LEGACY_MAPPING", match[1]);
  hubAssignments.set(match[1], match[2]);
}
if (hubAssignments.size < legacyRoutes.length)
  fail("NO_GO_NAV_MAPPING_INCOMPLETE", String(hubAssignments.size));

console.log(`NAV_LEGACY_ROUTES_PRESERVED:${legacyRoutes.length}`);
console.log(`NAV_CANONICAL_HUBS:${canonicalHubs.length}`);
console.log("NAV_DUPLICATE_GLOBAL_AUTHORITY:false");
console.log("NAV_EDEN_EXECUTIVE_REACHABLE_VIA_SYSTEM_HUB:true");
console.log("RESULT:EVA_NAVIGATION_MIGRATION_PASS");
