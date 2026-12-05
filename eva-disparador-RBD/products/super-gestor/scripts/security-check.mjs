import { readdir, readFile, writeFile } from "node:fs/promises";
import { spawnSync } from "node:child_process";
import path from "node:path";

const root = process.cwd();
const ignored = new Set([
  ".git",
  "node_modules",
  "dist",
  ".output",
  "coverage",
  ".generated",
  "validation/backups",
]);
const binaryExtensions = new Set([".jpg", ".jpeg", ".png", ".webp", ".pdf", ".zip", ".gz", ".ico"]);
const forbidden = [
  {
    code: "PRIVATE_KEY",
    pattern: /-----BEGIN (?:RSA |EC |OPENSSH )?PRIVATE KEY-----/,
  },
  { code: "OPENAI_KEY", pattern: /\bsk-[A-Za-z0-9_-]{20,}\b/ },
  {
    code: "SUPABASE_SERVICE_ROLE_LITERAL",
    pattern:
      /^SUPABASE_SERVICE_ROLE_KEY[ \t]*=[ \t]*(?!(?:local-service-role-key|replace-me)[ \t]*$|["']?\$\{)[^\r\n]*\S[^\r\n]*$/m,
  },
  {
    code: "PAGLOG_KEY_LITERAL",
    pattern:
      /^PAGLOG_(?:API_KEY|ADAPTER_SECRET)[ \t]*=[ \t]*(?!replace-me[ \t]*$|["']?\$\{)[^\r\n]*\S[^\r\n]*$/m,
  },
];

async function walk(directory, result) {
  for (const entry of await readdir(directory, { withFileTypes: true })) {
    const full = path.join(directory, entry.name);
    const relative = path.relative(root, full).replaceAll("\\", "/");
    if ([...ignored].some((item) => relative === item || relative.startsWith(`${item}/`))) {
      continue;
    }
    if (entry.isDirectory()) await walk(full, result);
    else if (!binaryExtensions.has(path.extname(entry.name).toLowerCase())) result.push(full);
  }
}

let files = [];
const git = spawnSync("git", ["rev-parse", "--is-inside-work-tree"], {
  cwd: root,
  encoding: "utf8",
});
if (git.status === 0 && git.stdout.trim() === "true") {
  const listed = spawnSync("git", ["ls-files"], { cwd: root, encoding: "utf8" });
  if (listed.status === 0) {
    files = listed.stdout
      .split("\n")
      .filter(Boolean)
      .map((file) => path.join(root, file))
      .filter((file) => !binaryExtensions.has(path.extname(file).toLowerCase()));
  }
}
if (files.length === 0) await walk(root, files);

const hits = [];
for (const file of files) {
  let content;
  try {
    content = await readFile(file, "utf8");
  } catch {
    continue;
  }
  for (const rule of forbidden) {
    if (rule.pattern.test(content)) {
      hits.push({ file: path.relative(root, file), code: rule.code });
    }
  }
}

const report = {
  generatedAt: new Date().toISOString(),
  fileCount: files.length,
  ok: hits.length === 0,
  hits,
};
await writeFile(
  path.join(root, "validation/security-check.json"),
  `${JSON.stringify(report, null, 2)}\n`,
);
console.log(JSON.stringify(report, null, 2));
if (!report.ok) process.exit(1);
