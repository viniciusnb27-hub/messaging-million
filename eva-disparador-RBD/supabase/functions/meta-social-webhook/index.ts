import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import type { RpcClient } from "../_shared/lead-intake.ts";
import {
  createMetaSocialHandler,
  signInbound,
  type SocialGate,
  type SocialLeadDetails,
} from "../_shared/meta-social.ts";

// Lead do Instagram/Facebook (Lead Ads e mensagens diretas) direto para a Eva (verify_jwt = false).
// Flag eva.meta_social_inbound desligada = 404. Segredos (só nomes; o dono cria os valores):
// META_SOCIAL_VERIFY_TOKEN, META_SOCIAL_APP_SECRET (ou META_APP_SECRET), META_PAGE_ACCESS_TOKEN,
// META_SOCIAL_INBOUND_KEY_ID e META_SOCIAL_INBOUND_KEY_SECRET (chave do crm-inbound-lead).
let cached: ReturnType<typeof createClient> | null = null;

function service(): ReturnType<typeof createClient> | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, { auth: { persistSession: false, autoRefreshToken: false } });
  return cached;
}

async function gate(ids: string[] | null): Promise<SocialGate | null> {
  const db = service();
  if (!db) return null;
  const { data, error } = await db.rpc("eva_meta_social_gate", { p_ids: ids });
  if (error || !data || typeof data !== "object") return null;
  return data as SocialGate;
}

const GRAPH_VERSION = /^v\d{1,2}\.\d$/.test(Deno.env.get("META_GRAPH_API_VERSION") ?? "")
  ? Deno.env.get("META_GRAPH_API_VERSION")!
  : "v23.0";

async function fetchLead(leadgenId: string): Promise<SocialLeadDetails | null> {
  const token = Deno.env.get("META_PAGE_ACCESS_TOKEN");
  if (!token || !/^\d{1,30}$/.test(leadgenId)) return null;
  const fields =
    "created_time,field_data,ad_id,adset_id,campaign_id,form_id,platform,is_organic,custom_disclaimer_responses";
  const response = await fetch(
    `https://graph.facebook.com/${GRAPH_VERSION}/${leadgenId}?fields=${fields}`,
    { headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(10_000) },
  );
  if (!response.ok) {
    console.log(JSON.stringify({ event: "meta_social_graph_error", status: response.status }));
    return null;
  }
  return (await response.json()) as SocialLeadDetails;
}

async function dmAllow(empresaId: string, senderId: string): Promise<boolean> {
  const db = service();
  if (!db) throw new Error("db_unavailable");
  const { data, error } = await db.rpc("eva_meta_social_dm_allow", {
    p_empresa: empresaId,
    p_sender: senderId,
  });
  if (error) throw new Error("dm_allow_failed");
  return data === true;
}

async function postInbound(
  empresaId: string,
  idempotencyKey: string,
  body: Record<string, unknown>,
): Promise<number> {
  const base = Deno.env.get("SUPABASE_URL");
  const keyId = Deno.env.get("META_SOCIAL_INBOUND_KEY_ID");
  const secret = Deno.env.get("META_SOCIAL_INBOUND_KEY_SECRET");
  if (!base || !keyId || !secret) throw new Error("inbound_not_configured");
  const raw = JSON.stringify(body);
  const timestamp = String(Date.now());
  const response = await fetch(`${base}/functions/v1/crm-inbound-lead`, {
    method: "POST",
    headers: {
      "Content-Type": "application/json",
      "x-eva-empresa-id": empresaId,
      "x-eva-key-id": keyId,
      "x-eva-timestamp": timestamp,
      "x-eva-signature": await signInbound(secret, timestamp, raw),
      "idempotency-key": idempotencyKey,
    },
    body: raw,
    signal: AbortSignal.timeout(15_000),
  });
  return response.status;
}

Deno.serve(
  createMetaSocialHandler({
    gate,
    client: () => service() as unknown as RpcClient | null,
    verifyToken: Deno.env.get("META_SOCIAL_VERIFY_TOKEN") ?? null,
    appSecret: Deno.env.get("META_SOCIAL_APP_SECRET") ?? Deno.env.get("META_APP_SECRET") ?? null,
    fetchLead,
    postInbound,
    dmAllow,
    log: (event) => console.log(JSON.stringify(event)),
  }),
);
