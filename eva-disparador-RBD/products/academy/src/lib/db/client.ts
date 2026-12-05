import "server-only";

import { Pool, type PoolClient, type QueryResultRow } from "pg";

let pool: Pool | null = null;

export function isAcademyDatabaseConfigured() {
  return Boolean(process.env.ACADEMY_DATABASE_URL || process.env.DATABASE_URL);
}

export function getAcademyPool() {
  const connectionString = process.env.ACADEMY_DATABASE_URL || process.env.DATABASE_URL;
  if (!connectionString) {
    throw new Error("ACADEMY_DATABASE_URL nao configurado.");
  }

  if (!pool) {
    pool = new Pool({
      connectionString,
      ssl: process.env.ACADEMY_DB_SSL === "true" ? { rejectUnauthorized: false } : undefined,
      max: 10,
      idleTimeoutMillis: 30_000,
    });
  }

  return pool;
}

export async function query<T extends QueryResultRow = QueryResultRow>(sql: string, values: unknown[] = []) {
  return getAcademyPool().query<T>(sql, values);
}

export async function transaction<T>(callback: (client: PoolClient) => Promise<T>) {
  const client = await getAcademyPool().connect();
  try {
    await client.query("BEGIN");
    const result = await callback(client);
    await client.query("COMMIT");
    return result;
  } catch (error) {
    await client.query("ROLLBACK");
    throw error;
  } finally {
    client.release();
  }
}
