import { readdir, readFile } from "node:fs/promises";
import path from "node:path";

const migrationsDir = path.resolve("supabase/migrations");
const migrations = (await readdir(migrationsDir)).filter((name) => name.endsWith(".sql")).sort();
const triggerDefinitions = new Map();

for (const migration of migrations) {
  const text = await readFile(path.join(migrationsDir, migration), "utf8");
  const uncommented = text.replace(/--.*$/gm, "");
  for (const match of uncommented.matchAll(/^\s*create\s+trigger\s+([a-zA-Z_][a-zA-Z0-9_]*)/gim)) {
    const name = match[1].toLowerCase();
    const line = uncommented.slice(0, match.index).split("\n").length;
    const definitions = triggerDefinitions.get(name) ?? [];
    definitions.push({ migration, line });
    triggerDefinitions.set(name, definitions);
  }
}

const duplicateTriggers = [...triggerDefinitions.entries()]
  .filter(([, definitions]) => definitions.length > 1)
  .map(([trigger, definitions]) => ({ trigger, definitions }));

const report = {
  generatedAt: new Date().toISOString(),
  migrationCount: migrations.length,
  databaseRequired: false,
  duplicateTriggers,
  nextGate:
    duplicateTriggers.length === 0
      ? "Supabase local may be started for dynamic certification."
      : "Do not start/reset or repair migration history until the duplicate DDL lineage is reconciled.",
};

console.log(JSON.stringify(report, null, 2));
if (duplicateTriggers.length > 0) process.exitCode = 1;
