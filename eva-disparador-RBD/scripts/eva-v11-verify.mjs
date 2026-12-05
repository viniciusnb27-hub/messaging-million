import { spawnSync } from "node:child_process";

const args = process.argv.slice(2);
const taskIndex = args.indexOf("--task");
const task = taskIndex >= 0 ? args[taskIndex + 1] : null;
const full = args.includes("--full");

if (!task) {
  console.error("Usage: node scripts/eva-v11-verify.mjs --task <ID> [--full]");
  process.exit(64);
}

const commands = [
  ["bun", ["run", "format:check"]],
  ["bun", ["run", "typecheck"]],
  ["bun", ["run", "test", "--", "tests/unit/eva-v11-precompiled-foundation.test.ts"]],
];

if (full) {
  commands.push(["bun", ["run", "lint"]]);
  commands.push(["bun", ["run", "test:coverage"]]);
  commands.push(["bun", ["run", "build:linux"]]);
}

for (const [command, commandArgs] of commands) {
  console.log(`> ${command} ${commandArgs.join(" ")}`);
  const result = spawnSync(command, commandArgs, {
    stdio: "inherit",
    shell: process.platform === "win32",
  });
  if (result.status !== 0) process.exit(result.status ?? 1);
}

console.log(`EVA_V11_VERIFY_${task}=PASS`);
