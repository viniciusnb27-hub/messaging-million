import { canonicalPhone } from "./phone.ts";

export type CampaignReplyLink = {
  campaignId: string;
  blastContactId: string;
};

const WHATSAPP_JID_SUFFIX = "@s.whatsapp.net";
export const CAMPAIGN_REPLY_WINDOW_DAYS = 7;

/**
 * Stored representations of one recipient in blast_contacts.phone. New rows
 * are canonical 13-digit numbers; historical rows may carry the provider JID
 * suffix and/or the 12-digit form without the mobile ninth digit.
 */
export function campaignReplyPhoneCandidates(contactNumber: string): string[] {
  const canonical = canonicalPhone(contactNumber);
  if (!canonical) return [];
  const numbers = new Set<string>([canonical]);
  // Only a mobile has a 12-digit legacy form (9 + 6-9); "55 11 9 3333 4444" is
  // never the landline "55 11 3333 4444".
  if (/^55\d{2}9[6-9]\d{7}$/.test(canonical)) {
    numbers.add(`${canonical.slice(0, 4)}${canonical.slice(5)}`);
  }
  const candidates = new Set<string>();
  for (const number of numbers) {
    candidates.add(number);
    candidates.add(`${number}${WHATSAPP_JID_SUFFIX}`);
  }
  return [...candidates];
}

/**
 * Finds the most recent campaign send of this agent to this contact on this
 * device. The lookup is keyed by campaign + device + phone (served by
 * blast_contacts_campaign_sent_device_idx), so there is no send-count window:
 * earlier campaign contacts keep matching however many messages the chip sent.
 * Only sends of the last CAMPAIGN_REPLY_WINDOW_DAYS count (the same 7 days as
 * private.eva_campaign_reply_route_eligible and the campaign_reply renewal):
 * an old campaign never pulls a new message back to the prospecting agent.
 */
export async function resolveCampaignReplyLink(
  supabase: any,
  params: { agentId: string; deviceId: string; contactNumber: string },
): Promise<CampaignReplyLink | null> {
  const canonical = canonicalPhone(params.contactNumber);
  const phones = campaignReplyPhoneCandidates(params.contactNumber);
  if (!canonical || phones.length === 0) return null;

  const { data: campaigns, error: campaignError } = await supabase
    .from("blast_campaigns")
    .select("id")
    .eq("agent_id", params.agentId);
  if (campaignError) throw campaignError;
  const campaignIds: string[] = (campaigns ?? [])
    .map((campaign: { id?: string | null }) => campaign.id)
    .filter((id: string | null | undefined): id is string => Boolean(id));
  if (campaignIds.length === 0) return null;

  const { data: contacts, error: contactError } = await supabase
    .from("blast_contacts")
    .select("id, campaign_id, phone, sent_at")
    .in("campaign_id", campaignIds)
    .eq("sent_device_id", params.deviceId)
    .in("phone", phones)
    .in("status", ["sent", "replied", "delivery_unknown"])
    .gte("sent_at", new Date(Date.now() - CAMPAIGN_REPLY_WINDOW_DAYS * 86_400_000).toISOString())
    .order("sent_at", { ascending: false, nullsFirst: false })
    .limit(1);
  if (contactError) throw contactError;

  const contact = (contacts ?? []).find(
    (candidate: { phone?: string | null; campaign_id?: string | null }) =>
      Boolean(candidate.campaign_id) &&
      campaignIds.includes(candidate.campaign_id as string) &&
      canonicalPhone(candidate.phone ?? "") === canonical,
  );
  if (!contact?.id || !contact.campaign_id) return null;

  return { campaignId: contact.campaign_id, blastContactId: contact.id };
}

/**
 * A prospecting agent may reply only to a contact that was actually sent by
 * one of its campaigns on the same device. This keeps unsolicited inbound
 * traffic on the receptive-agent path and makes the campaign exception
 * fail-closed when the campaign/contact cannot be proven.
 *
 * Inbound routing persists the link on the conversation. Every later message
 * re-proves that stored blast contact by primary key (same campaign, same
 * device, sent status, same phone, campaign owned by the agent) instead of
 * re-searching the device's recent sends.
 */
export async function hasCampaignReplyContext(
  supabase: any,
  params: { agentId: string; deviceId: string; conversationId: string },
): Promise<boolean> {
  const { data: conversation, error: conversationError } = await supabase
    .from("conversations")
    .select("id, agent_id, device_id, contact_number, campaign_id, blast_contact_id")
    .eq("id", params.conversationId)
    .maybeSingle();
  if (conversationError) throw conversationError;

  if (
    !conversation?.campaign_id ||
    !conversation.blast_contact_id ||
    conversation.agent_id !== params.agentId ||
    conversation.device_id !== params.deviceId
  ) {
    return false;
  }

  const { data: contact, error: contactError } = await supabase
    .from("blast_contacts")
    .select("id, campaign_id, phone")
    .eq("id", conversation.blast_contact_id)
    .eq("campaign_id", conversation.campaign_id)
    .eq("sent_device_id", params.deviceId)
    .in("status", ["sent", "replied", "delivery_unknown"])
    .maybeSingle();
  if (contactError) throw contactError;
  if (!contact?.id) return false;

  const contactPhone = canonicalPhone(conversation.contact_number ?? "");
  if (!contactPhone || canonicalPhone(contact.phone ?? "") !== contactPhone) return false;

  const { data: campaign, error: campaignError } = await supabase
    .from("blast_campaigns")
    .select("id")
    .eq("id", conversation.campaign_id)
    .eq("agent_id", params.agentId)
    .maybeSingle();
  if (campaignError) throw campaignError;
  return campaign?.id === conversation.campaign_id;
}
