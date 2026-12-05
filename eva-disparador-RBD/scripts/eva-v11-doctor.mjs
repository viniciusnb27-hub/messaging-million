import fs from "node:fs";
import { execSync } from "node:child_process";

const required = [
  "package.json",
  "src/App.tsx",
  "src/components/AppSidebar.tsx",
  "src/components/ProtectedRoute.tsx",
  "src/lib/eva/v11/runtime.ts",
  "src/lib/eva/v11/modules.ts",
  "docs/codex/eva-v11-tasks.json",
  "docs/codex/eva-v11-status.json",
];

let ok = true;
for (const file of required) {
  if (!fs.existsSync(file)) {
    console.error(`MISSING ${file}`);
    ok = false;
  }
}

try {
  const head = execSync("git rev-parse HEAD", { encoding: "utf8" }).trim();
  const branch = execSync("git branch --show-current", { encoding: "utf8" }).trim();
  const dirty = execSync("git status --porcelain", { encoding: "utf8" }).trim();
  console.log(`BRANCH ${branch || "detached"}`);
  console.log(`HEAD ${head}`);
  if (dirty) console.warn("WARN working tree contains changes; do not reset/clean automatically");
} catch {
  console.warn("WARN git metadata unavailable");
}

console.log(ok ? "EVA_V11_DOCTOR=PASS" : "EVA_V11_DOCTOR=FAIL");
process.exit(ok ? 0 : 1);
