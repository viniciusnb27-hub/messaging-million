import { createClient } from "https://esm.sh/@supabase/supabase-js@2.49.4";
import {
  createMetaLeadsHandler,
  type MetaLeadDetails,
  type RpcClient,
} from "../_shared/lead-intake.ts";

// Webhook do Meta Lead Ads (verify_jwt = false). GET: verificação com
// META_LEADS_VERIFY_TOKEN. POST: assinatura X-Hub-Signature-256 com META_APP_SECRET;
// os campos do lead vêm do Graph API com META_PAGE_ACCESS_TOKEN. Sem os segredos
// responde 503/403; sem a flag eva.lead_capture_ads da fonte, ignora o lead.
let cached: RpcClient | null = null;

function serviceClient(): RpcClient | null {
  if (cached) return cached;
  const url = Deno.env.get("SUPABASE_URL");
  const key = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) return null;
  cached = createClient(url, key, {
    auth: { persistSession: false, autoRefreshToken: false },
  }) as unknown as RpcClient;
  return cached;
}

const GRAPH_VERSION = /^v\d{1,2}\.\d$/.test(Deno.env.get("META_GRAPH_API_VERSION") ?? "")
  ? Deno.env.get("META_GRAPH_API_VERSION")!
  : "v23.0";

async function fetchLead(leadgenId: string): Promise<MetaLeadDetails | null> {
  const token = Deno.env.get("META_PAGE_ACCESS_TOKEN");
  if (!token || !/^\d{1,30}$/.test(leadgenId)) return null;
  const fields =
    "created_time,field_data,ad_id,adset_id,campaign_id,form_id,custom_disclaimer_responses";
  const response = await fetch(
    `https://graph.facebook.com/${GRAPH_VERSION}/${leadgenId}?fields=${fields}`,
    {
      headers: { Authorization: `Bearer ${token}` },
      signal: AbortSignal.timeout(10_000),
    },
  );
  if (!response.ok) {
    console.log(JSON.stringify({ event: "meta_leads_graph_error", status: response.status }));
    return null;
  }
  return (await response.json()) as MetaLeadDetails;
}

Deno.serve(
  createMetaLeadsHandler({
    client: serviceClient,
    verifyToken: Deno.env.get("META_LEADS_VERIFY_TOKEN") ?? null,
    appSecret: Deno.env.get("META_APP_SECRET") ?? null,
    fetchLead,
    log: (event) => console.log(JSON.stringify(event)),
  }),
);
