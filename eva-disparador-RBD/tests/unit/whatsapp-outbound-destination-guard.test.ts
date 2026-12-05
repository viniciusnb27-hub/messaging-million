import { readFile } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { canonicalBrazilianWhatsAppPhone } from "../../supabase/functions/_shared/phone";

const readProjectFile = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

describe("WhatsApp outbound destination guard", () => {
  it("normalizes the two authorized Brazilian mobile formats to E.164 digits", () => {
    expect(canonicalBrazilianWhatsAppPhone("41999955316")).toBe("5541999955316");
    expect(canonicalBrazilianWhatsAppPhone("41992345678")).toBe("5541992345678");
    expect(canonicalBrazilianWhatsAppPhone("+55 (41) 99995-5316")).toBe("5541999955316");
    expect(canonicalBrazilianWhatsAppPhone("123")).toBeNull();
  });

  it("enforces an expiring, campaign-scoped, one-shot server allowlist", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260811195600_whatsapp_outbound_destination_guard.sql",
    );

    expect(migration).toContain("private.eva_whatsapp_destination_allowlist");
    expect(migration).toContain("destination_hash text not null");
    expect(migration).toContain("campaign_id uuid not null");
    expect(migration).toContain("max_attempts integer not null default 1");
    expect(migration).toContain("destination.expires_at > now()");
    expect(migration).toContain("eva_reserve_whatsapp_destination");
    expect(migration).toContain("eva_whatsapp_destination_reservation_valid");
    expect(migration).toContain("eva_block_allowlist_queue_kernel");
    expect(migration).toContain("whatsapp destination allowlist rejected campaign");
    expect(migration).not.toContain("41999955316");
    expect(migration).not.toContain("41992345678");
  });

  it("reserves the destination before any campaign provider send", async () => {
    const processor = await readProjectFile("supabase/functions/blast-processor/index.ts");
    const atomicAt = processor.indexOf('"eva_reserve_authorized_whatsapp_device_dispatch"');
    const deviceLease = await readProjectFile(
      "supabase/migrations/20260907214000_eva_device_dispatch_lease.sql",
    );
    expect(deviceLease).toContain("public.eva_reserve_authorized_whatsapp_dispatch(");
    const errorAt = processor.indexOf("if (reservationError) return releaseDispatchClaim(");
    const denyAt = processor.indexOf("if (dispatchAuthorization?.allowed !== true)");
    const sendAt = processor.indexOf("await sendText(device, normalizedPhone");

    expect(atomicAt).toBeGreaterThan(0);
    expect(errorAt).toBeGreaterThan(atomicAt);
    expect(denyAt).toBeGreaterThan(errorAt);
    expect(sendAt).toBeGreaterThan(denyAt);
    expect(processor).not.toContain('"eva_reserve_whatsapp_destination"');
    expect(processor).not.toContain('"eva_whatsapp_destination_reservation_valid"');
    expect(processor).toContain('outcome: "destination_blocked"');
  });

  it("keeps reservation, revalidation and authorization in the service-only transaction", async () => {
    const migration = await readProjectFile(
      "supabase/migrations/20260905144808_eva_dispatch_reservation_atomic_preproduction.sql",
    );
    const reserveAt = migration.indexOf("if public.eva_reserve_whatsapp_destination(");
    const revalidateAt = migration.indexOf("if public.eva_whatsapp_destination_reservation_valid(");
    const authorizeAt = migration.indexOf(
      "v_authorization := public.eva_campaign_dispatch_authorize(",
    );
    const allowAt = migration.indexOf("return jsonb_build_object('allowed', true");
    expect(reserveAt).toBeGreaterThan(0);
    expect(revalidateAt).toBeGreaterThan(reserveAt);
    expect(authorizeAt).toBeGreaterThan(revalidateAt);
    expect(allowAt).toBeGreaterThan(authorizeAt);
    expect(migration).toContain("if auth.role() is distinct from 'service_role' then");
    expect(migration).toContain("raise exception 'service_role_required'");
    expect(migration).toContain(
      "if (v_authorization -> 'allowed') is distinct from 'true'::jsonb then",
    );
    expect(migration).toContain("raise exception 'dispatch_reservation_denied'");
    expect(migration).toContain("exception when others then");
    expect(migration).toContain("return jsonb_build_object('allowed', false, 'reason', v_reason)");
    expect(migration).toContain(
      "revoke all on function public.eva_reserve_authorized_whatsapp_dispatch",
    );
    expect(migration).toContain("from public, anon, authenticated;");
    expect(migration).toContain(
      "grant execute on function public.eva_reserve_authorized_whatsapp_dispatch",
    );
    expect(migration).toContain("to service_role;");
  });

  it("passes manual text and media destinations through the same guard", async () => {
    const [text, media, delivery] = await Promise.all([
      readProjectFile("supabase/functions/send-message/index.ts"),
      readProjectFile("supabase/functions/send-media/index.ts"),
      readProjectFile("supabase/functions/_shared/messageDelivery.ts"),
    ]);

    expect(text).toContain("conversation.contact_number");
    expect(media).toContain("contact_number");
    expect(delivery).toContain('"eva_whatsapp_destination_allowed"');
    expect(delivery).toContain("whatsapp_destination_not_allowed");
  });
});
