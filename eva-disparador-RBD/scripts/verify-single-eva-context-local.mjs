import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

const name = `eva-single-context-${process.pid}-${Date.now()}`;
const root = new URL("..", import.meta.url).pathname;
const run = (...args) => execFileSync("docker", args, { stdio: "inherit" });
let created = false;
try {
  run(
    "run",
    "--pull",
    "never",
    "--network",
    "none",
    "--rm",
    "-d",
    "--name",
    name,
    "--label",
    "eva.single-context.fixture=true",
    "-e",
    "POSTGRES_PASSWORD=eva_test",
    "-e",
    "POSTGRES_DB=eva_test",
    "postgres:17-alpine",
  );
  created = true;
  for (let i = 0; i < 30; i += 1) {
    try {
      execFileSync(
        "docker",
        ["exec", name, "psql", "-U", "postgres", "-d", "eva_test", "-c", "select 1"],
        { stdio: "ignore" },
      );
      break;
    } catch {
      if (i === 29) throw new Error("postgres_not_ready");
      await new Promise((resolve) => setTimeout(resolve, 500));
    }
  }
  for (const file of [
    "scripts/verify-single-eva-context-fixture.sql",
    "supabase/migrations/20260907213000_eva_single_owner_context_access.sql",
    "supabase/migrations/20260908001230_audited_single_owner_blast_contact_select.sql",
    "scripts/verify-single-eva-context-runtime.sql",
  ]) {
    execFileSync(
      "docker",
      ["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", "eva_test"],
      { input: readFileSync(`${root}/${file}`, "utf8"), stdio: ["pipe", "inherit", "inherit"] },
    );
  }
  console.log("SINGLE_EVA_CONTEXT_LOCAL_PASS");
} finally {
  if (created)
    try {
      run("rm", "-f", name);
    } catch {}
}
