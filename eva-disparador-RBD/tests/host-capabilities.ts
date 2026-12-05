import { spawnSync } from "node:child_process";
import { existsSync } from "node:fs";

// Some tests drive real shell scripts, git or POSIX file semantics. They skip
// with a reason on hosts that lack the capability (for example a Windows
// laptop), but CI must never skip them: there a missing capability fails.

function runs(command: string, args: string[]) {
  return spawnSync(command, args, { stdio: "ignore", timeout: 10_000 }).status === 0;
}

function skipUnless(available: boolean, capability: string): boolean {
  if (available) return false;
  if (process.env.CI) {
    throw new Error(`CI runner is missing ${capability}; these tests must not be skipped in CI.`);
  }
  console.warn(`[skip] ${capability} is unavailable on this host; Linux CI runs these tests.`);
  return true;
}

/** True when `bash` on PATH cannot run, so tests that spawn it must skip. */
export const skipWithoutBash = () => skipUnless(runs("bash", ["-c", "true"]), "bash");

/** True when `git` on PATH cannot run, so tests that drive it must skip. */
export const skipWithoutGit = () => skipUnless(runs("git", ["--version"]), "git");

/**
 * True when the host lacks /bin/bash, POSIX permission bits, symlinks for
 * unprivileged users or executable shebang fake CLIs on PATH (Windows).
 */
export const skipWithoutPosix = () =>
  skipUnless(
    process.platform !== "win32" && existsSync("/bin/bash") && runs("/bin/bash", ["-c", "true"]),
    "a POSIX host (/bin/bash, file modes, symlinks, shebang executables)",
  );
