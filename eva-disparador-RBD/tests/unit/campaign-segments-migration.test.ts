import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import { describe, expect, it } from "vitest";

const migration = readFileSync(
  resolve(process.cwd(), "supabase/migrations/20261114200000_eva_campanha_segmentos.sql"),
  "utf8",
);
const executable = migration
  .split("\n")
  .filter((line) => !line.trimStart().startsWith("--"))
  .join("\n");

describe("migration da campanha por segmentos (mei, b2b, restaurante)", () => {
  it("é aditiva e roda numa transação", () => {
    expect(executable).toMatch(/^begin;/m);
    expect(executable).toMatch(/^commit;/m);
    expect(executable).not.toMatch(/\bdrop\s+(table|column|schema)\b/i);
    expect(executable).not.toMatch(/\btruncate\b/i);
    expect(executable).not.toMatch(/disable row level security/i);
  });

  it("cria a coluna segmento e a tabela de segmentos com RLS", () => {
    expect(executable).toContain(
      "alter table public.blast_contacts add column if not exists segmento text",
    );
    expect(executable).toContain("segmento is null or segmento in ('mei', 'b2b', 'restaurante')");
    expect(executable).toContain("create table if not exists public.blast_campaign_segments");
    expect(executable).toContain(
      "campaign_id uuid not null references public.blast_campaigns(id) on delete cascade",
    );
    expect(executable).toContain("status in ('idle', 'running', 'paused', 'completed')");
    expect(executable).toContain("opening_messages jsonb not null default '[]'::jsonb");
    expect(executable).toContain("primary key (campaign_id, segmento)");
    expect(executable).toContain(
      "alter table public.blast_campaign_segments enable row level security",
    );
    expect(executable).toContain("private.crm_accessible_empresa_ids()");
    expect(executable).toContain("'campaigns:manage'");
  });

  it("status do segmento só muda pela RPC: authenticated lê e edita só as mensagens", () => {
    expect(executable).toContain(
      "revoke all on table public.blast_campaign_segments from public, anon, authenticated",
    );
    expect(executable).toContain(
      "grant select on table public.blast_campaign_segments to authenticated",
    );
    expect(executable).toContain(
      "grant update (opening_messages) on table public.blast_campaign_segments to authenticated",
    );
    expect(executable).not.toMatch(
      /grant (insert|delete)[^;]*blast_campaign_segments to authenticated/,
    );
    // A empresa vem da campanha, nunca do pedido.
    expect(executable).toContain(
      "new.empresa_id := (select c.empresa_id from public.blast_campaigns c where c.id = new.campaign_id)",
    );
  });

  it("a RPC de controle é DEFINER justificada, reusa as travas do disparo e fecha o GRANT", () => {
    expect(migration).toMatch(
      /-- SECURITY DEFINER \(justificativa\):[\s\S]*create or replace function public\.eva_campaign_segment_control/,
    );
    expect(executable).toContain("p_segmento not in ('mei', 'b2b', 'restaurante', 'all')");
    expect(executable).toContain("p_action not in ('start', 'pause')");
    expect(executable).toContain("private.eva_whatsapp_scope_admin_actor(v_empresa_id)");
    expect(executable).toContain("private.eva_campaign_launch_state(p_campaign_id)");
    expect(executable).toContain("c ->> 'code' <> 'no_pending_contacts'");
    expect(executable).toContain("'campaign_launch_blocked:%'");
    expect(executable).toContain("pause_code = 'manual'");
    expect(executable).toContain("'campaignStatus', v_status");
    expect(executable).toContain(
      "revoke all on function public.eva_campaign_segment_control(uuid, text, text) from public, anon",
    );
    expect(executable).toContain(
      "grant execute on function public.eva_campaign_segment_control(uuid, text, text) to authenticated",
    );
  });

  it("a fila só pega contato sem segmento ou de segmento em execução", () => {
    expect(executable).toContain("public.claim_blast_contacts(uuid, integer, uuid)");
    expect(executable).toContain(
      "contact.segmento is null or exists (select 1 from public.blast_campaign_segments segment",
    );
    expect(executable).toContain("public.eva_queue_plan_running_blasts(integer)");
    expect(executable).toContain("public.eva_queue_enqueue_next_blast_contact(uuid)");
    expect(executable).toContain(
      "c.segmento is null or exists (select 1 from public.blast_campaign_segments s",
    );
    expect(executable).toContain("perform private.eva_campaign_segments_settle(");
    expect(executable).toContain("set status = 'completed'");
  });

  it("parte da definição instalada e falha se o trecho esperado sumir", () => {
    const patched = executable.match(/pg_get_functiondef\(/g) ?? [];
    expect(patched.length).toBe(5);
    const guards =
      executable.match(/if v_new = v_def then\s+raise exception 'eva_campanha_segmentos:/g) ?? [];
    expect(guards.length).toBe(9);
  });

  it("o painel ao vivo ganha segments sem mudar as chaves atuais", () => {
    expect(executable).toContain("'segments', coalesce((select jsonb_agg(jsonb_build_object(");
    for (const key of [
      "total",
      "pending",
      "processing",
      "sent",
      "replied",
      "failed",
      "cancelled",
    ]) {
      expect(executable).toContain(`'${key}', n.${key}`);
    }
    expect(executable).toContain(
      "round(100.0 * (n.total - n.pending - n.processing) / nullif(n.total, 0))",
    );
    expect(executable).toMatch(/'totals', v_totals,\n\s+'segments'/);
  });

  it("a importação aceita o segmento e só abre lote de segmento novo ou idle", () => {
    expect(executable).toContain(
      "private.eva_campaign_import_leads_batch_core(uuid, text, jsonb, jsonb)",
    );
    expect(executable).toContain("p_filters ->> 'segmento'");
    expect(executable).toContain("'campaign_audience_invalid_segment'");
    expect(executable).toContain("select s.status = 'idle' from public.blast_campaign_segments s");
    expect(executable).toContain("source_person_type, destination_hash, segmento)");
    expect(executable).toContain("on conflict (campaign_id, segmento) do nothing");
  });

  it("segmento de blast_contacts só muda por service_role ou pelo banco, e só no UPDATE", () => {
    const guard = between(
      "create or replace function private.eva_blast_contacts_segmento_guard()",
      "revoke all on function private.eva_blast_contacts_segmento_guard()",
    );
    // SECURITY INVOKER de propósito: current_user precisa ser quem chama.
    expect(guard).toContain("returns trigger language plpgsql set search_path = ''");
    expect(guard).not.toMatch(/security definer/i);
    expect(guard).toContain("pg_catalog.current_setting('request.jwt.claims', true)");
    expect(guard).toContain("if new.segmento is not distinct from old.segmento then");
    expect(guard).toContain("v_role = 'service_role'");
    expect(guard).toContain("current_user in ('postgres', 'supabase_admin')");
    expect(guard).toContain("r.rolname = current_user and r.rolsuper");
    expect(guard).toContain("'blast_contact_segmento_read_only' using errcode = '42501'");
    expect(executable).toMatch(
      /create trigger blast_contacts_segmento_guard\n\s+before update on public\.blast_contacts\n/,
    );
  });

  it("a RPC de controle passa pela trava de quem chama antes do lock e confere a campanha", () => {
    const read = executable.indexOf(
      "select c.empresa_id into v_empresa_id from public.blast_campaigns c where c.id = p_campaign_id;",
    );
    const guard = executable.indexOf("private.eva_whatsapp_scope_admin_actor(v_empresa_id)");
    const lock = executable.indexOf(
      "select * into v_campaign from public.blast_campaigns c where c.id = p_campaign_id for update",
    );
    expect(read).toBeGreaterThan(-1);
    expect(guard).toBeGreaterThan(read);
    expect(lock).toBeGreaterThan(guard);
    expect(executable).toContain(
      "if v_campaign.id is null or v_campaign.empresa_id is distinct from v_empresa_id then",
    );
  });

  it("a RPC de controle roda com search_path vazio e nomes qualificados", () => {
    const body = between(
      "create or replace function public.eva_campaign_segment_control(",
      "revoke all on function public.eva_campaign_segment_control",
    );
    expect(body).toContain("security definer set search_path = ''");
    expect(body).not.toMatch(/search_path = pg_catalog/);
    // Toda função chamada é qualificada (coalesce e greatest são sintaxe SQL).
    expect(bareCalls(body).filter((name) => !["coalesce", "greatest"].includes(name))).toEqual([]);
    expect(body).toContain("pg_catalog.now()");
    expect(body).toContain("pg_catalog.jsonb_build_object(");
    expect(body).toContain("pg_catalog.jsonb_array_elements(");
  });

  it("opening_messages tem CHECK de no máximo 10 textos de 1 a 1000 caracteres", () => {
    const helper = between(
      "create or replace function private.eva_campaign_segment_opening_messages_valid(p_messages jsonb)",
      "revoke all on function private.eva_campaign_segment_opening_messages_valid(jsonb)",
    );
    expect(helper).toContain("returns boolean language plpgsql immutable set search_path = ''");
    expect(helper).toContain("pg_catalog.jsonb_typeof(p_messages) <> 'array'");
    expect(helper).toContain("pg_catalog.jsonb_array_length(p_messages) > 10");
    expect(helper).toContain("pg_catalog.jsonb_typeof(e.item) <> 'string'");
    expect(helper).toContain("pg_catalog.char_length(e.item #>> '{}') not between 1 and 1000");
    expect(executable).toContain(
      "check (private.eva_campaign_segment_opening_messages_valid(opening_messages))",
    );
    expect(executable).toContain(
      "grant execute on function private.eva_campaign_segment_opening_messages_valid(jsonb)\n  to authenticated, service_role",
    );
  });
});

function between(start: string, end: string) {
  const from = executable.indexOf(start);
  const to = executable.indexOf(end, from);
  expect(from).toBeGreaterThan(-1);
  expect(to).toBeGreaterThan(from);
  return executable.slice(from, to);
}

function bareCalls(body: string) {
  return [...body.matchAll(/(?:^|[^._a-z])([a-z_]+)\(/g)].map((m) => m[1]);
}
