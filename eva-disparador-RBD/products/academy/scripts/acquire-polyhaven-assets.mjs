import { createHash } from "node:crypto";
import { mkdir, writeFile } from "node:fs/promises";
import path from "node:path";

const root = process.cwd();
const cacheRoot = path.join(root, ".omx", "cache", "polyhaven");
const receiptRoot = path.join(root, "docs", "game", "licenses");
const modelIds = [
  "dining_chair_02",
  "bar_chair_round_01",
  "small_wooden_table_01",
  "potted_plant_02",
  "electric_stove",
];

async function download(url, target, expectedMd5) {
  const response = await fetch(url);
  if (!response.ok) throw new Error(`Download failed (${response.status}): ${url}`);
  const buffer = Buffer.from(await response.arrayBuffer());
  const md5 = createHash("md5").update(buffer).digest("hex");
  if (expectedMd5 && md5 !== expectedMd5) throw new Error(`MD5 mismatch for ${url}`);
  await mkdir(path.dirname(target), { recursive: true });
  await writeFile(target, buffer);
  return { path: path.relative(root, target).replaceAll("\\", "/"), bytes: buffer.byteLength, md5, url };
}

async function acquireModel(id) {
  const response = await fetch(`https://api.polyhaven.com/files/${id}`);
  if (!response.ok) throw new Error(`Poly Haven metadata unavailable for ${id}`);
  const files = await response.json();
  const gltf = files?.gltf?.["1k"]?.gltf;
  if (!gltf?.url || !gltf?.md5) throw new Error(`No 1K glTF package for ${id}`);
  const assetRoot = path.join(cacheRoot, id);
  const acquired = [await download(gltf.url, path.join(assetRoot, `${id}_1k.gltf`), gltf.md5)];
  for (const [relativePath, file] of Object.entries(gltf.include ?? {})) {
    acquired.push(await download(file.url, path.join(assetRoot, relativePath), file.md5));
  }
  return {
    id,
    source: `https://polyhaven.com/a/${id}`,
    api: `https://api.polyhaven.com/files/${id}`,
    supplier: "Poly Haven",
    license: "CC0",
    licenseUrl: "https://polyhaven.com/license",
    commercialUse: true,
    webDistribution: true,
    resolution: "1K",
    files: acquired,
  };
}

async function acquireHdri() {
  const id = "warm_restaurant";
  const response = await fetch(`https://api.polyhaven.com/files/${id}`);
  if (!response.ok) throw new Error(`Poly Haven metadata unavailable for ${id}`);
  const files = await response.json();
  const hdr = files?.hdri?.["1k"]?.hdr;
  if (!hdr?.url || !hdr?.md5) throw new Error(`No 1K HDR for ${id}`);
  return {
    id,
    source: `https://polyhaven.com/a/${id}`,
    api: `https://api.polyhaven.com/files/${id}`,
    supplier: "Poly Haven",
    license: "CC0",
    licenseUrl: "https://polyhaven.com/license",
    commercialUse: true,
    webDistribution: true,
    resolution: "1K HDR",
    files: [await download(hdr.url, path.join(cacheRoot, id, `${id}_1k.hdr`), hdr.md5)],
  };
}

await mkdir(receiptRoot, { recursive: true });
const receipts = [];
for (const id of modelIds) receipts.push(await acquireModel(id));
receipts.push(await acquireHdri());
await writeFile(
  path.join(receiptRoot, "polyhaven-restaurant-assets.json"),
  `${JSON.stringify({ acquiredAt: new Date().toISOString(), assets: receipts }, null, 2)}\n`,
  "utf8"
);
console.log(`Acquired ${receipts.length} CC0 assets with verified MD5 hashes.`);
