"use strict";

const fs = require("fs");
const { Pool } = require("pg");

async function main() {
  const [rawCpf, rawPassword] = fs.readFileSync(0, "utf8").split(/\r?\n/);
  const identifier = String(rawCpf || "").replace(/\D/g, "");
  const password = String(rawPassword || "");
  const response = await fetch("http://127.0.0.1:4100/api/auth/login", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({ identifier, password }),
  });
  console.log("internal_login_status=" + response.status);
  if (response.status !== 200) {
    const databaseUrl = process.env.SUPABASE_DB_URL || process.env.DATABASE_URL || "";
    if (databaseUrl) {
      const pool = new Pool({ connectionString: databaseUrl, ssl: databaseUrl.includes("sslmode=require") ? { rejectUnauthorized: false } : undefined });
      const audit = await pool.query(
        "select a.metadata->>'source' as source from public.central_audit_logs a join public.central_users u on u.id=a.actor_user_id where a.event_type='auth.login_failed' and (regexp_replace(coalesce(u.document, ''), '\\D', '', 'g')=$1 or regexp_replace(coalesce(u.cpf, ''), '\\D', '', 'g')=$1) order by a.created_at desc limit 1",
        [identifier],
      );
      console.log("internal_login_failure_source=" + (audit.rows[0]?.source || "unknown"));
      await pool.end();
    }
    process.exit(1);
  }
  const body = await response.json();
  if (!body?.user?.id || !Array.isArray(body.products)) process.exit(1);
}

main().catch((error) => {
  console.error(String(error?.message || error));
  process.exit(1);
});
