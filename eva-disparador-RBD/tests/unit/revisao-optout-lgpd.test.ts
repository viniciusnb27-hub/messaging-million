import { readFile, readdir } from "node:fs/promises";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";
import { canonicalBrazilianWhatsAppPhone } from "../../supabase/functions/_shared/phone.ts";

const read = (path: string) => readFile(resolve(process.cwd(), path), "utf8");

const MIGRATIONS = [
  "supabase/migrations/20261026430000_eva_revisao_optout_supressao.sql",
  "supabase/migrations/20261026430100_eva_revisao_consentimento_captacao.sql",
];

// Revisão 25/10/2026: quem pediu para sair não recebe mensagem (itens 3, 4, 5, 12, 13, 14, 16, 21, 22).
describe("opt-out pela API (item 3)", () => {
  it("grava a supressão por RPC e não pelo upsert que o índice por expressão recusa", async () => {
    const source = await read("supabase/functions/crm-inbound-lead/index.ts");
    expect(source).not.toContain('onConflict: "empresa_id,lead_id,channel,active"');
    expect(source).toContain('db.rpc("eva_crm_record_api_optout"');
  });

  it("deixa refazer uma chamada que falhou com a mesma chave e o mesmo payload", async () => {
    const source = await read("supabase/functions/crm-inbound-lead/index.ts");
    expect(source).toContain('previous.status !== "failed"');
    expect(source).toContain(
      '.update({ status: "received", error_code: null, completed_at: null })',
    );
    expect(source).toContain('.eq("status", "failed")');
  });

  it("a RPC não usa ON CONFLICT com alvo e grava com insert ... where not exists", async () => {
    const sql = await read(MIGRATIONS[0]);
    const body = sql.slice(sql.indexOf("function public.eva_crm_record_api_optout"));
    const insert = body.slice(0, body.indexOf("insert into public.crm_contact_preferences"));
    expect(insert).toContain("where not exists");
    expect(insert).toContain("on conflict do nothing");
    expect(insert).not.toMatch(/on conflict \(/);
  });
});

describe("telefone canônico (item 14)", () => {
  it("o lead é procurado pelas formas gravadas (phone e phone_br)", async () => {
    const source = await read("supabase/functions/crm-inbound-lead/index.ts");
    expect(source).toContain('["phone", "phone_br"]');
    expect(source).toContain("canonicalBrazilianWhatsAppPhone");
    expect(source).toContain('"phone_br"');
  });

  it("o mesmo número digitado de jeitos diferentes tem uma forma canônica só", () => {
    const forms = ["41988880001", "(41) 98888-0001", "+55 41 98888-0001", "5541988880001"];
    expect(new Set(forms.map((form) => canonicalBrazilianWhatsAppPhone(form)))).toEqual(
      new Set(["5541988880001"]),
    );
  });

  it("o opt-out recebido procura o lead por todas as formas do número", async () => {
    const sql = await read(MIGRATIONS[0]);
    expect(sql).toContain("identity.kind in ('phone', 'phone_br')");
    expect(sql).toContain("private.eva_phone_variants(v_destination)");
  });

  it("o blast procura a identidade em phone e phone_br e aceita mais de um lead", async () => {
    const source = await read("supabase/functions/blast-processor/index.ts");
    expect(source).toContain('.in("kind", ["phone", "phone_br"])');
    expect(source).not.toContain(".maybeSingle();\n  if (identityError) throw identityError;");
  });
});

describe("follow-up e blast respeitam supressão, preferência e status (itens 4, 12, 13)", () => {
  it("a lista de candidatos do motor descarta os bloqueados", async () => {
    const sql = await read(MIGRATIONS[0]);
    expect(sql).toContain(
      "alter function public.eva_followup_candidates(integer) rename to eva_followup_candidates_raw",
    );
    expect(sql).toContain(
      "where not private.eva_contact_whatsapp_blocked(raw.tenant_id, conversation_row.contact_number)",
    );
  });

  it("o bloqueio olha supressão por lead e por telefone, preferência e cliente cancelado, e falha fechado", async () => {
    const sql = await read(MIGRATIONS[0]);
    const body = sql.slice(
      sql.indexOf("function private.eva_contact_whatsapp_blocked"),
      sql.indexOf("function public.eva_whatsapp_contact_blocked"),
    );
    expect(body).toContain("crm_contact_suppressions");
    expect(body).toContain("suppression.destination_hash = any (v_hashes)");
    expect(body).toContain("preference_row.preference = 'opted_out'");
    expect(body).toContain("= 'CANCELADO'");
    expect(body).toMatch(/exception when others then\s+return true;/);
  });

  it("a Edge repete a checagem antes de enviar e trata erro da blacklist como bloqueio", async () => {
    const engine = await read("supabase/functions/followup-engine/index.ts");
    expect(engine.indexOf('"eva_whatsapp_contact_blocked"')).toBeLessThan(
      engine.indexOf("await deliverTextMessage("),
    );
    expect(engine).toContain("blError || !blRows");
  });

  it("o blast também consulta o bloqueio e não segue sem ler a blacklist", async () => {
    const source = await read("supabase/functions/blast-processor/index.ts");
    expect(source).toContain('"eva_whatsapp_contact_blocked"');
    expect(source).toContain("blacklistError || !blacklisted");
    expect(source).toContain("contactBlocked !== false");
  });

  it("o follow-up legado está aposentado: nada de conversa, lease ou envio", async () => {
    const source = await read("supabase/functions/followup-cron/index.ts");
    expect(source).toContain('skipped: "retired"');
    for (const forbidden of [
      "deliverTextMessage",
      "acquire_job_lease",
      '.from("conversations")',
      "OUTBOUND_MESSAGES_ENABLED",
    ]) {
      expect(source).not.toContain(forbidden);
    }
  });
});

describe("retry do blast com teto (item 21)", () => {
  it("o erro de limite do provedor só volta para a fila até o teto de tentativas", async () => {
    const source = await read("supabase/functions/blast-processor/index.ts");
    expect(source).toContain("const MAX_DELIVERY_ATTEMPTS = 5;");
    expect(source).toContain(
      'failure.category === "rate_limit" && contact.attempt_count < MAX_DELIVERY_ATTEMPTS',
    );
    expect(source).toContain("Limite de tentativas de envio atingido.");
  });
});

describe("descadastro de e-mail no CRM (item 22)", () => {
  it("propaga para a supressão e a preferência do CRM e falha alto se não gravar", async () => {
    const source = await read("supabase/functions/email-unsubscribe/index.ts");
    expect(source).toContain('service.rpc("eva_email_unsubscribe_to_crm"');
    expect(source).toContain("if (crmError) throw crmError;");
    const sql = await read(MIGRATIONS[0]);
    expect(sql).toContain("'email', 'descadastro de e-mail'");
    expect(sql).toContain("'email', 'opted_out'");
  });
});

describe("consentimento e confirmação do número (itens 5 e 16)", () => {
  it("o gatilho preserva a evidência e não atesta lead da captação", async () => {
    const sql = await read(MIGRATIONS[1]);
    expect(sql).toContain("coalesce(new.evidence, '{}'::jsonb) <> '{}'::jsonb");
    expect(sql).toContain("v_routing_source = 'eva_captacao'");
    expect(sql).toContain("on conflict (empresa_id, lead_id, channel) do nothing");
  });

  it("o formulário não aciona a abordagem sem confirmar o número", async () => {
    const sql = await read(MIGRATIONS[1]);
    expect(sql).toContain("v_first_touch := 'awaiting_confirmation'");
    expect(sql).toContain("'phoneday:'");
    expect(sql).toContain("'phone_confirmed', false");
    // Opt-out e conversa existente continuam valendo antes da espera.
    expect(sql.indexOf("v_first_touch := 'skipped_opted_out'")).toBeLessThan(
      sql.indexOf("v_first_touch := 'awaiting_confirmation'"),
    );
  });
});

describe("regras das migrations novas", () => {
  it("usam a faixa 2026102643xxxx e não ficam atrás de nenhuma outra", async () => {
    const files = (await readdir(resolve(process.cwd(), "supabase/migrations"))).sort();
    for (const migration of MIGRATIONS) {
      expect(migration.split("/").pop()).toMatch(/^2026102643\d{4}_/);
    }
    expect(files.filter((file) => file.startsWith("2026102643"))).toHaveLength(MIGRATIONS.length);
  });

  it("toda função SECURITY DEFINER nova tem revoke para public, anon e authenticated", async () => {
    for (const migration of MIGRATIONS) {
      const sql = await read(migration);
      const definitions = sql.split(/create or replace function /).slice(1);
      for (const definition of definitions) {
        const name = definition.slice(0, definition.indexOf("("));
        if (!/security definer/i.test(definition.slice(0, 700))) continue;
        expect(sql, `${name} precisa de revoke`).toMatch(
          new RegExp(
            `revoke all on function ${name.replace(".", "\\.")}\\([^)]*\\)\\s+from public, anon, authenticated`,
          ),
        );
      }
    }
  });

  it("textos e logs novos estão em português", async () => {
    for (const migration of MIGRATIONS) {
      const sql = await read(migration);
      expect(sql).not.toMatch(/--\s*(This|The|Fix|Fixes)\b/);
    }
  });

  it("não imprimem telefone, e-mail nem nome nos logs das Edges alteradas", async () => {
    for (const path of [
      "supabase/functions/followup-engine/index.ts",
      "supabase/functions/blast-processor/index.ts",
      "supabase/functions/email-unsubscribe/index.ts",
    ]) {
      const source = await read(path);
      for (const call of source.matchAll(/logEvent\("[a-z_]+",\s*\{([^}]*)\}/g)) {
        expect(call[1]).not.toMatch(
          /(^|[,{])\s*(phone|email|contact_number|contact_name|name)\s*:/i,
        );
      }
    }
  });
});
