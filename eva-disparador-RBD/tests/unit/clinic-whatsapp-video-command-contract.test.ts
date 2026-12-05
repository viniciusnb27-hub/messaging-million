import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";

const identityMigration = readFileSync(
  "supabase/migrations/20261015060200_eva_clinic_whatsapp_video_identity_confirmation.sql",
  "utf8",
);

describe("WhatsApp clinical video command", () => {
  it("keeps patient identity/provider destination server owned and records an idempotent receipt", () => {
    const migration = readFileSync(
      "supabase/migrations/20260909050639_eva_clinic_whatsapp_video_command.sql",
      "utf8",
    );
    const handler = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    expect(migration).toContain("eva_clinic_whatsapp_video_session_claim");
    expect(migration).toContain("p_idempotency_key uuid");
    expect(migration).toContain("eva_clinic_provider_bindings");
    expect(migration).toContain("crm_leads where conversation_id=p_conversation_id");
    expect(migration).toContain("private.eva_clinic_whatsapp_video_sessions");
    expect(handler).toContain("issueWhatsAppVideoSession");
    expect(handler).toContain("idempotencyKey: jobId");
    expect(handler).not.toMatch(/SEND_MAGIC_LINK[\\s\\S]{0,500}cpf:/);
  });

  it("requires current CPF confirmation against the same verified Auth phone before claiming PA", () => {
    expect(identityMigration).toContain(
      "drop function public.eva_clinic_whatsapp_video_session_claim(uuid,uuid)",
    );
    expect(identityMigration).toContain("p_confirmed_cpf text default null");
    expect(identityMigration).toContain("u.phone_confirmed_at is not null");
    expect(identityMigration).toContain("private.eva_patient_principal_phone(u.phone)=v_phone");
    expect(identityMigration).toContain("private.eva_patient_principal_phone(ip.phone)=v_phone");
    expect(identityMigration).toContain("p_confirmed_cpf is distinct from v_cpf");
    expect(identityMigration).toContain("window_started_at>v_now-interval '1 hour'");
    expect(identityMigration).toContain("failed_attempts between 0 and 3");
    expect(identityMigration).toContain("v_phone_attempts+1>=3");
    expect(identityMigration).toContain(
      "where conversation_id=p_conversation_id and idempotency_key=p_idempotency_key for update",
    );
    expect(identityMigration).toContain("where conversation_id=p_conversation_id)");
    expect(identityMigration).toContain("other_u.phone_confirmed_at is not null");
    expect(identityMigration).toContain("other_al.user_id<>al.user_id");
    expect(identityMigration).toContain("v_check.status<>'PENDING'");
    expect(identityMigration).toContain(
      "when v_check.status='CONSUMED' then 'CONSUMED' else 'PENDING' end",
    );
    expect(identityMigration.indexOf("if p_confirmed_cpf is null")).toBeLessThan(
      identityMigration.indexOf("select count(*)::integer into v_candidate_count"),
    );
    expect(identityMigration.indexOf("p_confirmed_cpf is distinct from v_cpf")).toBeLessThan(
      identityMigration.indexOf("and idempotency_key=p_idempotency_key for update"),
    );
    expect(identityMigration).not.toMatch(/cpf_digits\s+text|cpf_sha256|cpf_hash/i);
  });

  it("keeps the CPF in the current inbound request only and gives a neutral denial", () => {
    const handler = readFileSync("supabase/functions/process-message/index.ts", "utf8");
    const helper = readFileSync(
      "supabase/functions/_shared/clinic-whatsapp-video-session.ts",
      "utf8",
    );
    expect(handler).toContain('select("id, media_type, content")');
    expect(handler).toContain("incomingResult.error ||");
    // MobiMedical pelo WhatsApp: com a flag eva.whatsapp_cadastro_chat ligada o CPF desta mesma
    // mensagem chega lacrado pelo webhook (incomingSealedCpf), nunca de outra mensagem.
    expect(handler).toMatch(
      /extractCpfConfirmationFromInboundMessage\(\s*(?:incomingSealedCpf \?\? )?incomingMessageContent,?\s*\)/,
    );
    expect(handler).toContain("delete capturedFields.cpf");
    expect(handler).toContain(
      "Entre pelo portal oficial do paciente ou fale com o suporte da clínica",
    );
    expect(helper).toContain("p_confirmed_cpf: cpfConfirmation");
    expect(helper).toContain('claim.outcome === "NEED_CPF"');
    expect(helper).toContain("redactCpfCandidatesForModel");
    expect(handler).toContain("redactCpfCandidatesInHistory(normalized)");
    expect(handler).toContain("redactCpfCandidatesInHistory(history as any[])");
    expect(handler).toContain("historyContainsCpf &&");
    expect(handler).toContain('.select("id, role, content, created_at")');
    expect(handler).toContain('supabase.from("messages").update({ content }).eq("id", id)');
    expect(handler).toContain("redactionResults.some((result) => result.error)");
    expect(handler).toContain('reqFields.filter((field) => field.toLowerCase() !== "cpf")');
    expect(handler).toContain("if (whatsappVideoCpfConfirmationTurn) delete capturedFields.cpf");
    expect(handler).toContain("[CPF OMITIDO PARA CONFERÊNCIA SEGURA]");
  });
});
