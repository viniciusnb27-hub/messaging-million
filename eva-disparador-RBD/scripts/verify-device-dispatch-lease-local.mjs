import { execFileSync } from "node:child_process";
import { readFileSync } from "node:fs";

const name = `eva-device-lease-${process.pid}-${Date.now()}`;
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
    "eva.device-dispatch-lease.fixture=true",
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
      await new Promise((r) => setTimeout(r, 500));
    }
  }
  for (const file of [
    "scripts/verify-device-dispatch-lease-fixture.sql",
    "supabase/migrations/20260907214000_eva_device_dispatch_lease.sql",
    "scripts/verify-device-dispatch-lease-runtime.sql",
  ]) {
    const sql = readFileSync(`${root}/${file}`, "utf8");
    execFileSync(
      "docker",
      ["exec", "-i", name, "psql", "-v", "ON_ERROR_STOP=1", "-U", "postgres", "-d", "eva_test"],
      { input: sql, stdio: ["pipe", "inherit", "inherit"] },
    );
  }
  console.log("DEVICE_DISPATCH_LEASE_LOCAL_PASS");
} finally {
  if (created)
    try {
      run("rm", "-f", name);
    } catch {}
}
