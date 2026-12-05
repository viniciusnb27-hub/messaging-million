"use strict";

const fs = require("fs");
const { pbkdf2Sync, randomBytes, timingSafeEqual } = require("crypto");
const { Pool } = require("pg");

const hashConfig = { iterations: 310000, keyLength: 32, digest: "sha256" };

function hashSecret(secret) {
  const salt = randomBytes(16).toString("base64url");
  const hash = pbkdf2Sync(secret, salt, hashConfig.iterations, hashConfig.keyLength, hashConfig.digest).toString("base64url");
  return `pbkdf2_sha256$${hashConfig.iterations}$${salt}$${hash}`;
}

function verifySecret(secret, storedHash) {
  const [algorithm, iterations, salt, expectedHash] = String(storedHash || "").split("$");
  if (algorithm !== "pbkdf2_sha256" || !iterations || !salt || !expectedHash) return false;
  const actual = Buffer.from(pbkdf2Sync(secret, salt, Number(iterations), hashConfig.keyLength, hashConfig.digest).toString("base64url"));
  const expected = Buffer.from(expectedHash);
  return actual.length === expected.length && timingSafeEqual(actual, expected);
}

async function main() {
  const [rawCpf, rawPassword] = fs.readFileSync(0, "utf8").split(/\r?\n/);
  const cpf = String(rawCpf || "").replace(/\D/g, "");
  const password = String(rawPassword || "");

  if (!/^\d{11}$/.test(cpf)) throw new Error("invalid_smoke_cpf");
  if (password.length < 8) throw new Error("invalid_smoke_password");
  const databaseUrl = process.env.SUPABASE_DB_URL || process.env.DATABASE_URL || "";
  if (!databaseUrl) throw new Error("database_url_missing");

  const pool = new Pool({ connectionString: databaseUrl, ssl: databaseUrl.includes("sslmode=require") ? { rejectUnauthorized: false } : undefined });
  const client = await pool.connect();
  try {
    await client.query("begin");
    const found = await client.query(
      `select id, role, status
       from public.central_users
       where regexp_replace(coalesce(document, ''), '\\D', '', 'g')=$1
          or regexp_replace(coalesce(cpf, ''), '\\D', '', 'g')=$1
       for update`,
      [cpf],
    );
    if (found.rowCount !== 1) throw new Error(`central_user_match_count_${found.rowCount}`);
    const user = found.rows[0];
    if (user.status !== "active") throw new Error(`central_user_not_active_${user.status}`);

    const nextHash = hashSecret(password);
    if (!verifySecret(password, nextHash)) throw new Error("generated_hash_verification_failed");
    await client.query("update public.central_users set password_hash=$1, updated_at=now() where id=$2", [nextHash, user.id]);
    const persisted = await client.query("select password_hash from public.central_users where id=$1", [user.id]);
    if (!verifySecret(password, persisted.rows[0]?.password_hash)) throw new Error("persisted_hash_verification_failed");
    await client.query("update public.central_sessions set revoked_at=now() where user_id=$1 and revoked_at is null", [user.id]);
    const products = await client.query("select count(*)::int as count from public.central_user_products where user_id=$1", [user.id]);
    await client.query("commit");
    console.log(JSON.stringify({ accountReconciled: true, hashVerified: true, role: user.role, status: user.status, productCount: products.rows[0].count }));
  } catch (error) {
    await client.query("rollback").catch(() => {});
    throw error;
  } finally {
    client.release();
    await pool.end();
  }
}

main().catch((error) => {
  console.error(String(error?.message || error));
  process.exit(1);
});
