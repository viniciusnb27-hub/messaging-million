#!/usr/bin/env bash
set -euo pipefail
MODE="${1:-check}"
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
SOURCE_COMMIT="${EVA_MCP_UI_SOURCE_COMMIT:-9a8184778cd0f581fa0e8e5f50c269f14d880631}"
MODULES_BLOB="3ca44afaf89d2f1568eeebf34c8b134ee2b15acf"
ROUTES_BLOB="2c435639082f32cc44e2ee8f35f8f4aedbc0d4e7"
fail(){ printf 'NO_GO_MCP_UI_FASTPATH:%s\n' "$*" >&2; exit 2; }
[[ "$(git rev-parse HEAD:src/lib/eva/v11/modules.ts)" == "$MODULES_BLOB" ]] || fail "modules.ts drifted"
[[ "$(git rev-parse HEAD:src/lib/eva/v11/planned-routes.tsx)" == "$ROUTES_BLOB" ]] || fail "planned-routes.tsx drifted"
for path in src/pages/v11/McpControlV11Page.tsx src/pages/v11/McpToolsV11Page.tsx src/pages/v11/McpGovernanceV11Page.tsx; do git cat-file -e "$SOURCE_COMMIT:$path" 2>/dev/null || fail "source missing $path"; done
grep -q 'key: "automation.orchestra"' src/lib/eva/v11/modules.ts || fail "modules anchor missing"
grep -q '\["automation.orchestra", <OrchestraV11Page />\]' src/lib/eva/v11/planned-routes.tsx || fail "routes anchor missing"
if [[ "$MODE" == "check" ]]; then echo MCP_UI_FASTPATH_CHECK_PASS; exit 0; fi
[[ "$MODE" == "apply" ]] || fail "usage check|apply"
for path in src/pages/v11/McpControlV11Page.tsx src/pages/v11/McpToolsV11Page.tsx src/pages/v11/McpGovernanceV11Page.tsx; do git show "$SOURCE_COMMIT:$path" > "$path"; done
python3 - <<'PY'
from pathlib import Path
p=Path('src/lib/eva/v11/modules.ts'); s=p.read_text()
anchor='''  {\n    key: "automation.orchestra",\n    path: "/agentes/orquestra",\n    title: "Orquestra",\n    group: "Agentes e Automação",\n    capability: "orchestration.read",\n    flag: "eva.orchestration_center",\n    roles: ["admin", "c_level"],\n  },\n'''
addition=anchor+'''  {\n    key: "admin.mcp",\n    path: "/admin/mcp",\n    title: "Central MCP",\n    group: "Administração",\n    capability: "integrations.read",\n    flag: "eva.integrations_center",\n    roles: ["admin", "c_level"],\n  },\n  {\n    key: "admin.mcp.tools",\n    path: "/admin/mcp/tools",\n    title: "Registry de Tools MCP",\n    group: "Administração",\n    capability: "integrations.read",\n    flag: "eva.integrations_center",\n    roles: ["admin", "c_level"],\n  },\n  {\n    key: "admin.mcp.governance",\n    path: "/admin/mcp/governanca",\n    title: "Governança MCP",\n    group: "Administração",\n    capability: "integrations.read",\n    flag: "eva.integrations_center",\n    roles: ["admin", "c_level"],\n  },\n'''
if anchor not in s: raise SystemExit('modules anchor drifted')
s=s.replace(anchor,addition,1)
s=s.replace('''  "automation.orchestra",\n]);''','''  "automation.orchestra",\n  "admin.mcp",\n]);''',1)
p.write_text(s)
p=Path('src/lib/eva/v11/planned-routes.tsx'); s=p.read_text()
import_anchor='import OrchestraV11Page from "@/pages/v11/OrchestraV11Page";\n'
imports=import_anchor+'''import McpControlV11Page from "@/pages/v11/McpControlV11Page";\nimport McpToolsV11Page from "@/pages/v11/McpToolsV11Page";\nimport McpGovernanceV11Page from "@/pages/v11/McpGovernanceV11Page";\n'''
if import_anchor not in s: raise SystemExit('routes import anchor drifted')
s=s.replace(import_anchor,imports,1)
map_anchor='  ["automation.orchestra", <OrchestraV11Page />],\n'
map_add=map_anchor+'''  ["admin.mcp", <McpControlV11Page />],\n  ["admin.mcp.tools", <McpToolsV11Page />],\n  ["admin.mcp.governance", <McpGovernanceV11Page />],\n'''
if map_anchor not in s: raise SystemExit('routes map anchor drifted')
s=s.replace(map_anchor,map_add,1)
p.write_text(s)
PY
echo MCP_UI_FASTPATH_APPLIED
echo external_effects=false
