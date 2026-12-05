import { readFileSync } from "node:fs";
import { describe, expect, it } from "vitest";
import { pickInboundLeadMatch } from "../../supabase/functions/_shared/crm-inbound-lead-match.ts";

const source = readFileSync("supabase/functions/crm-inbound-lead/index.ts", "utf8");
const migration = readFileSync(
  "supabase/migrations/20261028120000_eva_crm_site_preferencia_whatsapp.sql",
  "utf8",
);

const ARCHIVED = "00000000-0000-4000-8000-00000000000a";
const ARCHIVED_2 = "00000000-0000-4000-8000-00000000000b";
const ACTIVE = "00000000-0000-4000-8000-000000000001";
const ACTIVE_2 = "00000000-0000-4000-8000-000000000002";

// Pré-cadastro do site dava 500 com o telefone de um lead arquivado (26/10, 13:55 UTC):
// crm_lead_archived_reference_denied (55000), da trava do arquivamento da MobiMedical.
describe("crm-inbound-lead: qual lead recebe a entrada", () => {
  it("sem identidade: lead novo", () => {
    expect(pickInboundLeadMatch([])).toEqual({ kind: "new", archivedLeadIds: [] });
  });

  it("só lead arquivado: lead novo, e o arquivado fica registrado", () => {
    expect(pickInboundLeadMatch([{ id: ARCHIVED, lifecycle_status: "archived" }])).toEqual({
      kind: "new",
      archivedLeadIds: [ARCHIVED],
    });
    expect(
      pickInboundLeadMatch([
        { id: ARCHIVED_2, lifecycle_status: "archived" },
        { id: ARCHIVED, lifecycle_status: "archived" },
      ]),
    ).toEqual({ kind: "new", archivedLeadIds: [ARCHIVED, ARCHIVED_2] });
  });

  it("lead ativo e arquivado com o mesmo telefone: fica o ativo, sem conflito", () => {
    expect(
      pickInboundLeadMatch([
        { id: ARCHIVED, lifecycle_status: "archived" },
        { id: ACTIVE, lifecycle_status: "active" },
      ]),
    ).toEqual({ kind: "matched", leadId: ACTIVE, archivedLeadIds: [ARCHIVED] });
  });

  it("lead perdido, convertido ou qualificado continua sendo o lead da pessoa", () => {
    for (const status of ["lost", "converted", "qualified", null]) {
      expect(pickInboundLeadMatch([{ id: ACTIVE, lifecycle_status: status }])).toEqual({
        kind: "matched",
        leadId: ACTIVE,
        archivedLeadIds: [],
      });
    }
  });

  it("dois leads não arquivados continuam sendo conflito (409)", () => {
    expect(
      pickInboundLeadMatch([
        { id: ACTIVE, lifecycle_status: "active" },
        { id: ACTIVE_2, lifecycle_status: "lost" },
        { id: ARCHIVED, lifecycle_status: "archived" },
      ]),
    ).toEqual({ kind: "conflict" });
  });
});

describe("crm-inbound-lead: lead novo sobre lead arquivado", () => {
  it("lê o estado dos leads das identidades e decide pela regra compartilhada", () => {
    expect(source).toContain('.select("id,lifecycle_status")');
    expect(source).toContain("pickInboundLeadMatch(");
    expect(source).toContain('"identity_conflict"');
  });

  it("nunca atualiza o lead arquivado: o update do lead casado só roda com um lead ativo", () => {
    expect(source).toContain('leadId: match.kind === "matched" ? match.leadId : null');
    expect(source).toContain("const overArchived = !leadId && archivedLeadIds.length > 0;");
  });

  it("grava o contato só depois de passar as identidades para o lead novo", () => {
    const insertAt = source.indexOf('.from("crm_leads")\n        .insert(');
    const contactNull = source.indexOf("contact_number: overArchived ? null");
    const bindPhone = source.indexOf('bindIdentity(db, empresaId, resolvedLeadId, "phone",');
    const bindEmail = source.indexOf('bindIdentity(db, empresaId, resolvedLeadId, "email",');
    const contactUpdate = source.indexOf(
      ".update({ contact_number: phone ?? input.phone ?? null, primary_email: email })",
    );
    expect(insertAt).toBeGreaterThan(0);
    expect(contactNull).toBeGreaterThan(insertAt);
    expect(source).toContain("primary_email: overArchived ? null : email");
    expect(bindPhone).toBeGreaterThan(contactNull);
    expect(bindEmail).toBeGreaterThan(bindPhone);
    expect(contactUpdate).toBeGreaterThan(bindEmail);
  });

  it("a auditoria do lead novo guarda só os ids dos arquivados, sem dado pessoal", () => {
    expect(source).toContain("archived_lead_ids: archivedLeadIds");
  });
});

// LGPD: lead do site ficava opted_in no WhatsApp sem a caixa opcional marcada.
describe("20261028120000: preferência de WhatsApp do site", () => {
  const body = migration.slice(
    migration.indexOf("create or replace function private.eva_enforce_campaign_consent_precedence"),
  );

  it("guarda o que o site mandou, depois do opt-out, da supressão e da evidência", () => {
    const optOut = body.indexOf("if new.preference = 'opted_out' then");
    const suppression = body.indexOf("from public.crm_contact_suppressions suppression");
    const evidence = body.indexOf("coalesce(new.evidence, '{}'::jsonb) <> '{}'::jsonb");
    const site = body.indexOf("if new.source = 'site_mobimedical' then");
    const attestation = body.indexOf("new.source := 'operator_attestation_eva_ingress_20260907';");
    expect(suppression).toBeGreaterThan(0);
    expect(optOut).toBeGreaterThan(suppression);
    expect(evidence).toBeGreaterThan(optOut);
    expect(site).toBeGreaterThan(evidence);
    expect(attestation).toBeGreaterThan(site);
  });

  it("caixa desmarcada não apaga consentimento real de outra fonte", () => {
    expect(body).toContain(
      "old.source is distinct from 'operator_attestation_eva_ingress_20260907'",
    );
    expect(body).toContain("new.preference := old.preference;");
  });

  it("o opt-out anterior continua intocável e a função segue sem EXECUTE para os papéis", () => {
    expect(body).toContain(
      "if tg_op = 'UPDATE' and old.preference = 'opted_out' and new.preference <> 'opted_out' then",
    );
    expect(migration).toMatch(
      /revoke all on function private\.eva_enforce_campaign_consent_precedence\(\)\s+from public, anon, authenticated, service_role;/,
    );
  });
});
