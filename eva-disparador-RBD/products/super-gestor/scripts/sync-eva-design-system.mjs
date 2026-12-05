import { cp, mkdir, readFile, readdir, rm, writeFile } from "node:fs/promises";
import { existsSync } from "node:fs";
import path from "node:path";
import { createHash } from "node:crypto";
import { execFile, spawnSync } from "node:child_process";
import { promisify } from "node:util";

const execFileAsync = promisify(execFile);
const root = process.cwd();
const generatedClone = path.join(root, ".generated/eva-design-source");
const configuredPath = process.env.EVA_REPO_PATH
  ? path.resolve(process.env.EVA_REPO_PATH)
  : path.resolve(root, "../eva-disparador");
const target = path.join(root, "packages/yatta-ui/src/eva");
const fallback = path.join(root, "design-system/eva-snapshot");

async function hasSources(candidate) {
  return (
    existsSync(path.join(candidate, "src/components/ui")) &&
    existsSync(path.join(candidate, "src/styles.css"))
  );
}

async function cloneIfConfigured() {
  const repository = process.env.EVA_GITHUB_REPOSITORY ?? "yattatecnologia-stack/eva-disparador";
  const url = process.env.EVA_REPO_URL;
  if (!url && !process.env.GITHUB_TOKEN && !process.env.GH_TOKEN) return null;
  await rm(generatedClone, { recursive: true, force: true });
  await mkdir(path.dirname(generatedClone), { recursive: true });
  try {
    const token = process.env.GH_TOKEN || process.env.GITHUB_TOKEN;
    const ghAvailable =
      spawnSync("gh", ["--version"], {
        encoding: "utf8",
        timeout: 10_000,
      }).status === 0;

    if (token && ghAvailable) {
      await execFileAsync(
        "gh",
        ["repo", "clone", repository, generatedClone, "--", "--depth", "1"],
        { env: process.env },
      );
    } else if (url) {
      await execFileAsync("git", ["clone", "--depth", "1", url, generatedClone], {
        env: process.env,
      });
    } else if (token) {
      const basic = Buffer.from(`x-access-token:${token}`).toString("base64");
      await execFileAsync(
        "git",
        ["clone", "--depth", "1", `https://github.com/${repository}.git`, generatedClone],
        {
          env: {
            ...process.env,
            GIT_CONFIG_COUNT: "1",
            GIT_CONFIG_KEY_0: "http.https://github.com/.extraheader",
            GIT_CONFIG_VALUE_0: `AUTHORIZATION: basic ${basic}`,
          },
        },
      );
    } else {
      return null;
    }
    return (await hasSources(generatedClone)) ? generatedClone : null;
  } catch (error) {
    console.warn(
      `Não foi possível clonar a EVA: ${error instanceof Error ? error.message : String(error)}`,
    );
    return null;
  }
}

async function hashFile(file) {
  return createHash("sha256")
    .update(await readFile(file))
    .digest("hex");
}

async function walk(dir, files) {
  if (!existsSync(dir)) return;
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) await walk(full, files);
    else files.push({ path: path.relative(root, full), sha256: await hashFile(full) });
  }
}

async function gitMetadata(sourceRoot) {
  try {
    const sourceCommit = (
      await execFileAsync("git", ["-C", sourceRoot, "rev-parse", "HEAD"])
    ).stdout.trim();
    const sourceDirty =
      (await execFileAsync("git", ["-C", sourceRoot, "status", "--porcelain"])).stdout.trim()
        .length > 0;
    return { sourceCommit, sourceDirty };
  } catch {
    return { sourceCommit: null, sourceDirty: null };
  }
}

async function copyEva(sourceRoot) {
  await rm(target, { recursive: true, force: true });
  await mkdir(target, { recursive: true });
  await cp(path.join(sourceRoot, "src/components/ui"), path.join(target, "components"), {
    recursive: true,
  });
  await mkdir(path.join(target, "hooks"), { recursive: true });
  for (const hook of ["use-mobile.tsx", "use-toast.ts"]) {
    const sourceHook = path.join(sourceRoot, "src/hooks", hook);
    if (existsSync(sourceHook)) await cp(sourceHook, path.join(target, "hooks", hook));
  }
  await cp(path.join(sourceRoot, "src/styles.css"), path.join(target, "eva-styles.css"));
  if (existsSync(path.join(sourceRoot, "src/lib/utils.ts")))
    await cp(path.join(sourceRoot, "src/lib/utils.ts"), path.join(target, "utils.ts"));
  if (existsSync(path.join(sourceRoot, "src/assets")))
    await cp(path.join(sourceRoot, "src/assets"), path.join(target, "assets"), { recursive: true });
  const metadata = await gitMetadata(sourceRoot);
  const files = [];
  await walk(target, files);
  const exact = Boolean(metadata.sourceCommit) && metadata.sourceDirty === false;
  const manifest = {
    mode: "eva-repository",
    sourceRoot,
    ...metadata,
    exactSnapshot: exact,
    generatedAt: new Date().toISOString(),
    files,
  };
  await writeFile(
    path.join(root, "design-system/eva-manifest.json"),
    JSON.stringify(manifest, null, 2) + "\n",
  );
  await writeFile(
    path.join(root, "design-system/eva-source.json"),
    JSON.stringify(
      { exact_snapshot: exact, source: "eva-repository", sourceRoot, ...metadata, files },
      null,
      2,
    ) + "\n",
  );
  console.log(
    `Design EVA sincronizado: ${metadata.sourceCommit ?? "sem commit"}; dirty=${String(metadata.sourceDirty)}.`,
  );
}

async function copyFallback() {
  if (!existsSync(fallback)) throw new Error("Clone da EVA e snapshot fallback não encontrados.");
  await rm(target, { recursive: true, force: true });
  await mkdir(target, { recursive: true });
  await cp(fallback, target, { recursive: true });
  const files = [];
  await walk(target, files);
  const manifest = {
    mode: "fallback-snapshot",
    sourceRoot: fallback,
    generatedAt: new Date().toISOString(),
    warning: "Sincronize o clone limpo da EVA antes de produção.",
    files,
  };
  await writeFile(
    path.join(root, "design-system/eva-manifest.json"),
    JSON.stringify(manifest, null, 2) + "\n",
  );
  await writeFile(
    path.join(root, "design-system/eva-source.json"),
    JSON.stringify(
      {
        exact_snapshot: false,
        source: "fallback",
        sourceRoot: fallback,
        sourceCommit: null,
        sourceDirty: null,
        files,
      },
      null,
      2,
    ) + "\n",
  );
  console.log("Snapshot visual fallback aplicado; produção continua bloqueada.");
}

let sourceRoot = (await hasSources(configuredPath)) ? configuredPath : null;
if (!sourceRoot) sourceRoot = await cloneIfConfigured();
if (sourceRoot) await copyEva(sourceRoot);
else await copyFallback();
