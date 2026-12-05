import fs from "node:fs/promises";
import path from "node:path";
import process from "node:process";
import pg from "pg";

const { Pool } = pg;

const connectionString = process.env.ACADEMY_DATABASE_URL || process.env.DATABASE_URL;

if (!connectionString) {
  console.error("ACADEMY_DATABASE_URL nao configurado. Abortando migrations.");
  process.exit(1);
}

const pool = new Pool({
  connectionString,
  ssl: process.env.ACADEMY_DB_SSL === "true" ? { rejectUnauthorized: false } : undefined,
});

const migrationsDir = path.join(process.cwd(), "supabase", "migrations");

async function main() {
  await pool.query(`
    CREATE TABLE IF NOT EXISTS public.schema_migrations (
      version TEXT PRIMARY KEY,
      applied_at TIMESTAMPTZ NOT NULL DEFAULT now()
    )
  `);

  const files = (await fs.readdir(migrationsDir))
    .filter((file) => file.endsWith(".sql"))
    .sort();

  for (const file of files) {
    const already = await pool.query("SELECT 1 FROM public.schema_migrations WHERE version = $1", [file]);
    if (already.rowCount) {
      console.log(`migration skip ${file}`);
      continue;
    }

    const sql = await fs.readFile(path.join(migrationsDir, file), "utf8");
    console.log(`migration apply ${file}`);
    await pool.query("BEGIN");
    try {
      await pool.query(sql);
      await pool.query("INSERT INTO public.schema_migrations (version) VALUES ($1)", [file]);
      await pool.query("COMMIT");
    } catch (error) {
      await pool.query("ROLLBACK");
      throw error;
    }
  }
}

main()
  .then(async () => {
    await pool.end();
  })
  .catch(async (error) => {
    console.error(error);
    await pool.end();
    process.exit(1);
  });
