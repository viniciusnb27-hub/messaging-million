import { readFile, readdir, stat, writeFile } from "node:fs/promises";
import path from "node:path";
const root = process.cwd();
const packageFiles = [];
async function walk(dir) {
  for (const entry of await readdir(dir, { withFileTypes: true })) {
    if (["node_modules", "dist", ".git"].includes(entry.name)) continue;
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) await walk(full);
    else if (entry.name === "package.json") packageFiles.push(full);
  }
}
await walk(root);
const components = [];
for (const file of packageFiles) {
  const pkg = JSON.parse(await readFile(file, "utf8"));
  components.push({
    type: "library",
    name: pkg.name ?? path.basename(path.dirname(file)),
    version: pkg.version ?? "0.0.0",
    path: path.relative(root, file),
    dependencies: { ...(pkg.dependencies ?? {}), ...(pkg.devDependencies ?? {}) },
  });
}
const sbom = {
  bomFormat: "CycloneDX-inspired",
  specVersion: "1.5",
  serialNumber: `urn:uuid:${crypto.randomUUID()}`,
  version: 1,
  metadata: {
    timestamp: new Date().toISOString(),
    component: { type: "application", name: "yatta-super-gestor", version: "3.0.0" },
  },
  components,
};
await writeFile(path.join(root, "SBOM.json"), JSON.stringify(sbom, null, 2) + "\n");
console.log(`SBOM gerado com ${components.length} componentes.`);
