import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const read = (name: string) =>
  readFileSync(resolve(process.cwd(), "supabase/migrations", name), "utf8");

const migration = read("20261114210000_eva_campanha_checagem_whatsapp_envio.sql");
const executable = migration
  .split("\n")
  .filter((line) => !line.trimStart().startsWith("--"))
  .join("\n");

// Definições de onde partem os trechos trocados (wrapper da importação, painel e segmentos).
const sources = [
  "20261031140000_eva_base_leads_whatsapp_confirmado.sql",
  "20261024270400_eva_campaign_launch_control.sql",
  "20261114200000_eva_campanha_segmentos.sql",
]
  .map(read)
  .join("\n");

describe("migration da checagem de WhatsApp no envio", () => {
  it("é aditiva e roda numa transação", () => {
    expect(executable).toMatch(/^begin;/m);
    expect(executable).toMatch(/^commit;/m);
    expect(executable).not.toMatch(/\bdrop\s+(table|column|schema)\b/i);
    expect(executable).not.toMatch(/\btruncate\b/i);
    expect(executable).not.toMatch(/disable row level security/i);
  });

  it("cria as colunas da checagem com os estados do contrato", () => {
    expect(executable).toContain(
      "alter table public.blast_contacts add column if not exists whatsapp_check text",
    );
    expect(executable).toContain(
      "alter table public.blast_contacts add column if not exists whatsapp_checked_at timestamptz",
    );
    expect(executable).toContain(
      "add column if not exists whatsapp_check_attempts smallint not null default 0",
    );
    expect(executable).toContain(
      "whatsapp_check is null or whatsapp_check in ('pending', 'ok', 'missing', 'error')",
    );
  });

  it("a RPC do resultado é DEFINER justificada, só service_role e confere o claim_token", () => {
    expect(migration).toMatch(
      /-- SECURITY DEFINER \(justificativa\):[\s\S]*create or replace function public\.eva_blast_contact_whatsapp_result/,
    );
    expect(executable).toContain("p_contact_id uuid, p_result text, p_claim_token uuid");
    expect(executable).toContain("returns void");
    expect(executable).toContain("coalesce(auth.role(), '') <> 'service_role'");
    expect(executable).toContain("status::text = 'processing' and claim_token = p_claim_token");
    expect(executable).toContain("'blast_contact_claim_lost' using errcode = '55000'");
    expect(executable).toContain(
      "revoke all on function public.eva_blast_contact_whatsapp_result(uuid, text, uuid)\n  from public, anon, authenticated",
    );
    expect(executable).toContain(
      "grant execute on function public.eva_blast_contact_whatsapp_result(uuid, text, uuid) to service_role",
    );
    expect(executable).not.toMatch(/eva_blast_contact_whatsapp_result[^;]*to authenticated/);
  });

  it("missing cancela com sem_whatsapp e error tenta de novo em 10 min, até 3 vezes", () => {
    expect(executable).toMatch(
      /whatsapp_check = 'missing'[\s\S]*status = 'cancelled', error_message = 'sem_whatsapp'/,
    );
    expect(executable).toContain("v_contact.whatsapp_check_attempts + 1 >= 3");
    expect(executable).toContain("status = 'cancelled', error_message = 'checagem_falhou'");
    expect(executable).toContain(
      "status = 'pending', next_attempt_at = pg_catalog.now() + interval '10 minutes'",
    );
    // Devolvido ou cancelado, o contato sai do kernel para o planejador seguir.
    expect(
      executable.match(/queued_at = null, queue_message_id = null, queue_lane = null/g)?.length,
    ).toBe(3);
  });

  it("a fila não pega contato sem WhatsApp: ele fica cancelled e a fila só lê pending/processing", () => {
    const consolidation = read("20260808160647_eva_v11_consolidation.sql");
    for (const fn of ["eva_queue_enqueue_next_blast_contact", "claim_blast_contacts"]) {
      const start = consolidation.indexOf(`create or replace function public.${fn}(`);
      const body = consolidation.slice(start, consolidation.indexOf("end; $$;", start));
      expect(body).toMatch(
        /status='pending' and coalesce\([a-z]+\.next_attempt_at,now\(\)\)<=now\(\)/,
      );
      expect(body).not.toContain("'cancelled'");
    }
  });

  it("a importação aceita não confirmado só com whatsapp_check = on_send e segmento", () => {
    expect(executable).toContain(
      "v_on_send boolean := coalesce(p_filters ->> 'whatsapp_check', '') = 'on_send'",
    );
    expect(executable).toContain("(e.v ->> 'whatsapp_confirmado' = 'true' or v_on_send)");
    expect(executable).toContain("'campaign_audience_on_send_requires_segment'");
    expect(executable).toContain("else 'a_checar' end");
    expect(executable).toContain("else coalesce(c.whatsapp_check, 'pending') end");
    expect(executable).toContain("when r.confirmado then 'ok'");
  });

  it("o painel ganha noWhatsapp em totals e em segments", () => {
    expect(executable).toContain(
      "'noWhatsapp', count(*) filter (where whatsapp_check = 'missing')",
    );
    expect(executable).toContain("'noWhatsapp', n.no_whatsapp");
    expect(executable).toContain(
      "(count(*) filter (where c.whatsapp_check = 'missing'))::integer as no_whatsapp",
    );
    // missing é cancelled: o progress do segmento (total - pending - processing) já o conta.
    expect(sources).toContain(
      "round(100.0 * (n.total - n.pending - n.processing) / nullif(n.total, 0))",
    );
  });

  it("parte da definição instalada, falha se o trecho sumir e cada trecho existe na origem", () => {
    expect(executable.match(/pg_get_functiondef\(/g)?.length).toBe(2);
    const guards =
      executable.match(/if v_new = v_def then\s+raise exception 'eva_checagem_whatsapp_envio:/g) ??
      [];
    expect(guards.length).toBe(10);
    const froms = [...executable.matchAll(/replace\(v_def,\n\s+\$f\$([\s\S]*?)\$f\$,/g)].map(
      (m) => m[1],
    );
    expect(froms.length).toBe(10);
    for (const from of froms) expect(sources).toContain(from);
  });

  it("a checagem de blast_contacts só muda por service_role ou pelo banco, e só no UPDATE", () => {
    const guard = between(
      "create or replace function private.eva_blast_contacts_whatsapp_check_guard()",
      "revoke all on function private.eva_blast_contacts_whatsapp_check_guard()",
    );
    // SECURITY INVOKER de propósito: current_user precisa ser quem chama.
    expect(guard).toContain("returns trigger language plpgsql set search_path = ''");
    expect(guard).not.toMatch(/security definer/i);
    expect(guard).toContain("pg_catalog.current_setting('request.jwt.claims', true)");
    for (const column of ["whatsapp_check", "whatsapp_checked_at", "whatsapp_check_attempts"]) {
      expect(guard).toContain(`new.${column} is not distinct from old.${column}`);
    }
    expect(guard).toContain("v_role = 'service_role'");
    expect(guard).toContain("current_user in ('postgres', 'supabase_admin')");
    expect(guard).toContain("r.rolname = current_user and r.rolsuper");
    expect(guard).toContain("'blast_contact_whatsapp_check_read_only' using errcode = '42501'");
    expect(executable).toMatch(
      /create trigger blast_contacts_whatsapp_check_guard\n\s+before update on public\.blast_contacts\n/,
    );
  });

  it("a RPC do resultado roda com search_path vazio e nomes qualificados", () => {
    const body = between(
      "create or replace function public.eva_blast_contact_whatsapp_result(",
      "revoke all on function public.eva_blast_contact_whatsapp_result",
    );
    expect(body).toContain("security definer set search_path = ''");
    expect(body).not.toMatch(/search_path = pg_catalog/);
    const bare = [...body.matchAll(/(?:^|[^._a-z])([a-z_]+)\(/g)].map((m) => m[1]);
    expect(bare.filter((name) => name !== "coalesce")).toEqual([]);
    expect(body).toContain("pg_catalog.jsonb_build_object('whatsapp', 'confirmado')");
    expect(body).not.toMatch(/[^.]now\(\)/);
  });
});

function between(start: string, end: string) {
  const from = executable.indexOf(start);
  const to = executable.indexOf(end, from);
  expect(from).toBeGreaterThan(-1);
  expect(to).toBeGreaterThan(from);
  return executable.slice(from, to);
}
