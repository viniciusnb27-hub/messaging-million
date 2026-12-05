// Two independent psql sessions in the existing disposable laboratory database.
// No database password, provider secret, production host or committed fixture.
// Run from this repository root with Node; every SQL mutation is rolled back.
import { readFileSync } from "node:fs";
import { spawn } from "node:child_process";

const migrations = [
  "20261004045830_eva_patient_native_auth_bff.sql",
  "20261005013511_eva_patient_registration_native_session.sql",
  "20261005152216_eva_patient_verified_identity.sql",
  "20261007013800_eva_patient_limited_first_access.sql",
  "20261007050310_eva_clinic_paid_access_priority.sql",
  "20261007053601_eva_patient_plan_checkout_dependents.sql",
  "20261007170603_eva_mobimedical_plan_lsx_catalog_v2.sql",
  "20261007174626_eva_clinic_trial_207_provisioning.sql",
  "20261007193327_eva_patient_monthly_subscription_lifecycle.sql",
  "20261007193930_eva_patient_clinical_financial_sync.sql",
  "20261007201959_eva_patient_clinical_terminal_receipts.sql",
  "20261007215218_eva_patient_finance_scoped_activation.sql",
];
const transactionBody = (sql) => sql.replace(/^\s*(begin|commit|rollback);\s*$/gim, "");
const migrated = migrations
  .map((file) => transactionBody(readFileSync(`supabase/migrations/${file}`, "utf8")))
  .join("\n");
const fixture = transactionBody(
  readFileSync("supabase/tests/database/eva_patient_finance_scoped_activation.test.sql", "utf8"),
);
const parts = fixture.split("-- SCOPED_CONCURRENCY_PROBE");
if (parts.length !== 2) throw new Error("Scoped concurrency fixture marker changed");
const connections = [];
function connect(label) {
  const child = spawn(
    "ssh",
    [
      "-o",
      "BatchMode=yes",
      "-o",
      "ServerAliveInterval=15",
      "-o",
      "ServerAliveCountMax=2",
      "eva-codex-eva",
      "docker exec -i supabase_db_eva-revendas-local-20261004 psql -X -qAt -U postgres -d postgres -v ON_ERROR_STOP=1",
    ],
    { stdio: ["pipe", "pipe", "pipe"] },
  );
  const state = { child, label, output: "", closed: false, code: null, listeners: [] };
  child.stdout.on("data", (chunk) => {
    state.output += chunk.toString();
    for (const listener of state.listeners) listener();
  });
  child.stderr.on("data", (chunk) => process.stderr.write(chunk));
  child.on("error", (error) => {
    state.closed = true;
    state.code = error.message;
    for (const listener of state.listeners) listener();
  });
  child.on("close", (code) => {
    state.closed = true;
    state.code = code;
    for (const listener of state.listeners) listener();
  });
  child.stdin.on("error", () => {});
  connections.push(state);
  return state;
}
function waitFor(state, marker) {
  return new Promise((resolve, reject) => {
    const inspect = () => {
      if (marker ? state.output.includes(marker) : state.closed) {
        clearTimeout(timer);
        state.listeners = state.listeners.filter((item) => item !== inspect);
        if (state.closed && state.code !== 0)
          reject(new Error(`${state.label} exited ${state.code}`));
        else resolve();
      } else if (state.closed) {
        clearTimeout(timer);
        reject(new Error(`${state.label} closed before ${marker}`));
      }
    };
    const timer = setTimeout(() => reject(new Error(`${state.label} timed out`)), 45_000);
    state.listeners.push(inspect);
    inspect();
  });
}

try {
  const holder = connect("lock holder");
  holder.child.stdin.write(`\\o /dev/stdout
begin;
set local application_name='eva_scoped_concurrency_lock_fixture';
set local idle_in_transaction_session_timeout='20s';
select pg_advisory_xact_lock(hashtextextended('finance:asaas_payment_inbox_process',0));
select 'SCOPED_LOCK_READY';
\\o
`);
  await waitFor(holder, "SCOPED_LOCK_READY");
  const worker = connect("scoped worker");
  worker.child.stdin.write(`\\o /dev/stdout
begin;
set local application_name='eva_scoped_concurrency_worker_fixture';
set local idle_in_transaction_session_timeout='20s';
${migrated}\n${parts[0]}
set local statement_timeout='2s';
select extensions.is(pg_temp.scope_process(),'{"claimed":0,"processed":0,"held":0,"externalEffects":false}'::jsonb,'second-session global lock makes scoped batch nonblocking and empty');
select extensions.is(public.eva_finance_asaas_payment_inbox_process(25)->>'claimed','0','legacy call shares the same second-session global lock');
select extensions.is((select sum(processing_attempts)::integer from private.eva_finance_asaas_event_inbox where event_id like 'scope-event-%'),0,'busy batch never claims any mixed-scope row');
select extensions.is(current_setting('eva.asaas_inbox_scope'),'','busy scoped batch still restores local context');
set local statement_timeout=0;
select 'SCOPED_BUSY_PROBE_DONE';
\\o
`);
  await waitFor(worker, "SCOPED_BUSY_PROBE_DONE");
  holder.child.stdin.end("rollback;\n");
  await waitFor(holder);
  worker.child.stdin.end(`${parts[1]}\nrollback;\n`);
  await waitFor(worker);
  const tap = worker.output.split("\n").filter((line) => /^(ok |not ok |#|1\.\.)/.test(line));
  for (const line of tap) process.stdout.write(`${line}\n`);
  const plan = tap.find((line) => /^1\.\.[0-9]+$/.test(line));
  if (
    !plan ||
    tap.some((line) => /^not ok |^# Looks like/.test(line)) ||
    tap.filter((line) => line.startsWith("ok ")).length !== Number(plan.slice(3))
  ) {
    throw new Error("Scoped two-session pgTAP proof failed");
  }
  process.stdout.write("SCOPED_TWO_SESSION_ROLLBACK_PROOF_PASS\n");
} finally {
  for (const connection of connections) {
    if (!connection.closed) {
      connection.child.stdin.end("rollback;\n");
      connection.child.kill("SIGTERM");
    }
  }
}
