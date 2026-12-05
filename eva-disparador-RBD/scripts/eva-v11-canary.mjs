const environment = process.env.EVA_ENVIRONMENT || "local";
const url = process.env.SUPABASE_URL?.replace(/\/+$/, "");
const key = process.env.SUPABASE_SERVICE_ROLE_KEY;
if (!url || !key) throw new Error("SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY are required.");

if (
  environment === "production" &&
  process.env.EVA_CANARY_CONFIRM !== "I_UNDERSTAND_PRODUCTION_CANARY"
) {
  throw new Error("Production canary requires EVA_CANARY_CONFIRM=I_UNDERSTAND_PRODUCTION_CANARY.");
}

const args = process.argv.slice(2);
const action = args[0] || "status";
const empresaId = process.env.EVA_EMPRESA_ID;
if (!empresaId) throw new Error("EVA_EMPRESA_ID is required.");

const RUNTIME_GATES = ["finance_posting", "sales_commission"];

function option(name) {
  const prefix = `--${name}=`;
  return args.find((arg) => arg.startsWith(prefix))?.slice(prefix.length) ?? null;
}

async function rpc(name, body) {
  const response = await fetch(`${url}/rest/v1/rpc/${name}`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      Authorization: `Bearer ${key}`,
      apikey: key,
    },
    body: JSON.stringify(body),
  });
  const text = await response.text();
  if (!response.ok) throw new Error(`${name}:${response.status}:${text.slice(0, 500)}`);
  return text ? JSON.parse(text) : null;
}

async function resolveUsers(value) {
  if (!value) return null;
  const tokens = value
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean);
  const ids = tokens.filter((token) => /^[0-9a-f-]{36}$/i.test(token));
  const emails = tokens.filter((token) => token.includes("@"));
  if (emails.length) {
    const query = new URLSearchParams({ select: "id,email" });
    const encoded = emails.map((email) => `"${email.replaceAll('"', "")}"`).join(",");
    query.set("email", `in.(${encoded})`);
    const response = await fetch(`${url}/rest/v1/profiles?${query}`, {
      headers: { Authorization: `Bearer ${key}`, apikey: key },
    });
    if (!response.ok) throw new Error(`profiles_lookup:${response.status}`);
    const rows = await response.json();
    const found = new Map(rows.map((row) => [String(row.email).toLowerCase(), row.id]));
    for (const email of emails) {
      const id = found.get(email.toLowerCase());
      if (!id) throw new Error(`unknown_user_email:${email}`);
      ids.push(id);
    }
  }
  return [...new Set(ids)];
}

async function setRuntimeGate(gateKey, enabled, reason) {
  if (!RUNTIME_GATES.includes(gateKey)) {
    throw new Error(`Unknown runtime gate: ${gateKey}`);
  }
  return rpc("eva_admin_set_runtime_gate", {
    p_empresa_id: empresaId,
    p_gate_key: gateKey,
    p_enabled: enabled,
    p_reason: reason,
  });
}

if (action === "status") {
  const [featureFlags, runtimeGates] = await Promise.all([
    rpc("eva_admin_feature_flag_status", { p_empresa_id: empresaId }),
    rpc("eva_admin_runtime_gate_status", { p_empresa_id: empresaId }),
  ]);
  console.log(JSON.stringify({ featureFlags, runtimeGates }, null, 2));
  process.exit(0);
}

if (action === "runtime-status") {
  console.log(
    JSON.stringify(
      await rpc("eva_admin_runtime_gate_status", { p_empresa_id: empresaId }),
      null,
      2,
    ),
  );
  process.exit(0);
}

if (action === "disable-all") {
  const reason = option("reason") || "Emergency V11 disable-all";
  const status = await rpc("eva_admin_feature_flag_status", { p_empresa_id: empresaId });
  for (const row of status.flags ?? []) {
    if (!String(row.flagKey || "").startsWith("eva.")) continue;
    await rpc("eva_admin_set_feature_flag", {
      p_empresa_id: empresaId,
      p_flag_key: row.flagKey,
      p_enabled: false,
      p_allowed_user_ids: null,
      p_allowed_position_keys: null,
      p_allowed_business_unit_ids: null,
      p_reason: reason,
    });
  }
  for (const gateKey of RUNTIME_GATES) {
    await setRuntimeGate(gateKey, false, reason);
  }
  console.log("All EVA feature flags and runtime gates disabled for the selected empresa.");
  process.exit(0);
}

if (["runtime-enable", "runtime-disable"].includes(action)) {
  const gateKey = args[1];
  const reason = option("reason");
  if (!reason) throw new Error("--reason=... is required.");
  const result = await setRuntimeGate(gateKey, action === "runtime-enable", reason);
  console.log(JSON.stringify(result, null, 2));
  process.exit(0);
}

if (!["enable", "disable"].includes(action)) {
  throw new Error(
    "Usage: status | runtime-status | runtime-enable <gate> | runtime-disable <gate> | enable <flag> | disable <flag> | disable-all",
  );
}

const flag = args[1];
if (!flag?.startsWith("eva.")) throw new Error("A valid eva.* feature flag is required.");
const enabled = action === "enable";
const users = await resolveUsers(option("users"));
const positions =
  option("positions")
    ?.split(",")
    .map((item) => item.trim())
    .filter(Boolean) ?? null;
const units =
  option("units")
    ?.split(",")
    .map((item) => item.trim())
    .filter(Boolean) ?? null;
const reason = option("reason");
if (!reason) throw new Error("--reason=... is required.");

if (enabled && environment !== "local" && !users?.length && !positions?.length && !units?.length) {
  throw new Error(
    "Global enable is forbidden outside local. Provide --users, --positions or --units.",
  );
}

const result = await rpc("eva_admin_set_feature_flag", {
  p_empresa_id: empresaId,
  p_flag_key: flag,
  p_enabled: enabled,
  p_allowed_user_ids: users,
  p_allowed_position_keys: positions,
  p_allowed_business_unit_ids: units,
  p_reason: reason,
});
console.log(JSON.stringify(result, null, 2));
