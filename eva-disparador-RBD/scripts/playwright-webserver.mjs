import { spawn, spawnSync } from "node:child_process";

const isWindows = process.platform === "win32";
const candidates = [
  { command: isWindows ? "bun.cmd" : "bun", args: ["run", "start"] },
  { command: isWindows ? "pnpm.cmd" : "pnpm", args: ["run", "start"] },
];

const candidate = candidates.find(({ command }) => {
  const result = spawnSync(command, ["--version"], {
    stdio: "ignore",
    shell: isWindows,
  });
  return result.status === 0;
});

if (!candidate) {
  console.error("Unable to start Playwright webServer: neither bun nor pnpm is available.");
  process.exit(127);
}

async function run(command, args) {
  return await new Promise((resolve, reject) => {
    const task = spawn(command, args, {
      stdio: "inherit",
      env: process.env,
      shell: isWindows,
    });

    task.once("error", reject);
    task.once("exit", (code, signal) => {
      if (signal) {
        reject(new Error(`Playwright webServer command stopped with ${signal}.`));
      } else if (code !== 0) {
        reject(new Error(`Playwright webServer command exited with ${code ?? 1}.`));
      } else {
        resolve();
      }
    });
  });
}

if (process.env.PLAYWRIGHT_E2E_BUILD === "1") {
  try {
    await run(candidate.command, ["run", "build:linux"]);
  } catch (error) {
    console.error(error);
    process.exit(1);
  }
}

const child = spawn(candidate.command, candidate.args, {
  stdio: "inherit",
  env: process.env,
  shell: isWindows,
});

child.once("error", (error) => {
  console.error(error);
  process.exit(1);
});

child.once("exit", (code, signal) => {
  if (signal) {
    process.kill(process.pid, signal);
    return;
  }
  process.exit(code ?? 0);
});

for (const signal of ["SIGINT", "SIGTERM"]) {
  process.once(signal, () => {
    child.kill(signal);
  });
}
