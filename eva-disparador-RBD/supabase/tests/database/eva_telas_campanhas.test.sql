-- Telas F5 (27/10): arquivar campanha, ritmo de campanha parada, público real e
-- correção de acentos. Tudo é dado sintético e volta no rollback; nenhum
-- provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8270500-0000-4000-8000-000000000001', 'f5-owner@example.invalid'),
  ('e8270500-0000-4000-8000-000000000002', 'f5-director@example.invalid'),
  ('e8270500-0000-4000-8000-000000000003', 'f5-member@example.invalid'),
  ('e8270500-0000-4000-8000-000000000004', 'f5-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8270500-0000-4000-8000-000000000001', true),
  ('e8270500-0000-4000-8000-000000000002', true),
  ('e8270500-0000-4000-8000-000000000003', true),
  ('e8270500-0000-4000-8000-000000000004', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('e8270500-0000-4000-8000-000000000001', 'c_level'),
  ('e8270500-0000-4000-8000-000000000002', 'c_level'),
  ('e8270500-0000-4000-8000-000000000002', 'admin')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e8270500-0000-4000-8000-000000000001', 'Synthetic F5 owner')
on conflict (singleton) do update set user_id = excluded.user_id;
insert into public.crm_empresas(id, name, slug) values
  ('e8270500-0000-4000-8000-000000000010', 'F5 fixture', 'f5-fixture');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000001', 'admin', true),
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000002', 'admin', true),
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000003', 'admin', true);
-- Diretoria e membro com campaigns:manage na empresa; só a Diretoria tem os papéis globais.
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000002', 'campaigns:manage', 'grant', 'Synthetic F5 director'),
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000002', 'integrations.read', 'grant', 'Synthetic F5 director'),
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000003', 'campaigns:manage', 'grant', 'Synthetic F5 member'),
  ('e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000003', 'integrations.read', 'grant', 'Synthetic F5 member');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8270500-0000-4000-8000-000000000030', 'e8270500-0000-4000-8000-000000000001',
   'e8270500-0000-4000-8000-000000000010', 'F5 prospecting', 'prospecting', 'active');

insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds,
  scheduled_at)
select ('e8270500-0000-4000-8000-0000000001' || k)::uuid, 'e8270500-0000-4000-8000-000000000001',
  'e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000030', 'F5 ' || k, s::public.campaign_status,
  'whatsapp', 90, case when k = '01' then now() + interval '1 day' end
from (values ('01', 'pending'), ('02', 'paused'), ('03', 'completed'), ('04', 'running'), ('05', 'paused'),
             ('06', 'paused'), ('07', 'pending')) v(k, s)
where k <> '04';
-- A campanha rodando entra sem os gatilhos (o de disparo exigiria o WhatsApp ligado).
set local session_replication_role = replica;
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8270500-0000-4000-8000-000000000104', 'e8270500-0000-4000-8000-000000000001',
  'e8270500-0000-4000-8000-000000000010', 'e8270500-0000-4000-8000-000000000030', 'F5 04', 'running', 'whatsapp', 90);
set local session_replication_role = origin;
insert into public.blast_contacts(id, campaign_id, phone, status) values
  ('e8270500-0000-4000-8000-000000000201', 'e8270500-0000-4000-8000-000000000101', '5541988000001', 'pending'),
  ('e8270500-0000-4000-8000-000000000202', 'e8270500-0000-4000-8000-000000000102', '5541988000002', 'sent'),
  ('e8270500-0000-4000-8000-000000000203', 'e8270500-0000-4000-8000-000000000102', '5541988000003', 'pending'),
  ('e8270500-0000-4000-8000-000000000205', 'e8270500-0000-4000-8000-000000000105', '5541988000005', 'processing'),
  ('e8270500-0000-4000-8000-000000000271', 'e8270500-0000-4000-8000-000000000107', '5541988000071', 'pending'),
  ('e8270500-0000-4000-8000-000000000272', 'e8270500-0000-4000-8000-000000000107', '5541988000072', 'pending'),
  ('e8270500-0000-4000-8000-000000000273', 'e8270500-0000-4000-8000-000000000107', '5541988000073', 'pending'),
  ('e8270500-0000-4000-8000-000000000274', 'e8270500-0000-4000-8000-000000000107', '5541988000074', 'replied');
-- Um dos pendentes da campanha 07 pediu para sair.
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('e8270500-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test',
  private.eva_whatsapp_destination_hash('5541988000072'));
insert into public.email_campaigns(id, user_id, empresa_id, name, category, topic, status, from_name, from_email,
  subject_template, html_template)
values ('e8270500-0000-4000-8000-000000000150', 'e8270500-0000-4000-8000-000000000001',
  'e8270500-0000-4000-8000-000000000010', 'F5 e-mail', 'marketing', 'teste', 'draft', 'Eva',
  'contato@example.invalid', 'Oi', '<p>Oi</p>');

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_maintenance() returns void language sql as $$
  select set_config('request.jwt.claims', '', true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', '', true);
$$;

-- Permissões: a tela chega nas três RPCs; os ajudantes ficam privados.
select ok(not has_function_privilege('anon', 'public.eva_campaign_archive(uuid,text,text)', 'EXECUTE'), 'anon cannot archive');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_archive(uuid,text,text)', 'EXECUTE'), 'signed-in users reach archive');
select ok(not has_function_privilege('anon', 'public.eva_campaign_set_pace(uuid,integer,time,time,smallint[],text)', 'EXECUTE'), 'anon cannot change pace');
select ok(has_function_privilege('authenticated', 'public.eva_campaign_audience_summary(uuid)', 'EXECUTE'), 'signed-in users reach the audience summary');
select ok(not has_function_privilege('authenticated', 'private.eva_campaign_is_director(uuid,uuid)', 'EXECUTE'), 'the director helper stays private');
select ok(not has_function_privilege('authenticated', 'private.eva_fix_mojibake(text)', 'EXECUTE'), 'the text fixer stays private');

-- Quem não é Diretoria não arquiva.
select pg_temp.act_as('e8270500-0000-4000-8000-000000000004');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_director_required');
select pg_temp.act_as('e8270500-0000-4000-8000-000000000003');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_director_required');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000102', 120, '08:00', '20:00', array[1,2,3]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_pace_director_required');

-- Pedidos inválidos.
select pg_temp.act_as('e8270500-0000-4000-8000-000000000001');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'whatsapp', 'x')$q$,
  'campaign_archive_invalid_request');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'sms', 'Limpeza da tela')$q$,
  'campaign_archive_invalid_request');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000999', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_not_found');

-- O dono arquiva a pendente agendada: some da tela, sai do agendador, contatos ficam.
select is((public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'whatsapp', 'Limpeza da tela')->>'replayed')::boolean,
  false, 'the owner archives a pending campaign');
select ok((select archived_at is not null and archived_by = 'e8270500-0000-4000-8000-000000000001' and scheduled_at is null
  and status::text = 'pending' from public.blast_campaigns where id = 'e8270500-0000-4000-8000-000000000101'),
  'archived, unscheduled and with its status untouched');
select is((select count(*)::integer from public.blast_contacts where campaign_id = 'e8270500-0000-4000-8000-000000000101'),
  1, 'no contact is deleted');
select is((public.eva_campaign_archive('e8270500-0000-4000-8000-000000000101', 'whatsapp', 'Limpeza da tela')->>'replayed')::boolean,
  true, 'archiving twice replays');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'CAMPAIGN_ARCHIVED'
  and aggregate_id = 'e8270500-0000-4000-8000-000000000101'), 1, 'one ledger row for the archive');
select is((select payload->>'previousStatus' from public.eva_event_ledger where event_type = 'CAMPAIGN_ARCHIVED'
  and aggregate_id = 'e8270500-0000-4000-8000-000000000101'), 'pending', 'the ledger keeps the previous status');

-- Só a RPC mexe nas colunas de arquivo, e arquivada não volta a rodar.
select pg_temp.expect_error($q$update public.blast_campaigns set archived_at = null where id = 'e8270500-0000-4000-8000-000000000101'$q$,
  'campaign_archive_must_use_rpc');
select pg_temp.act_as_maintenance();
select pg_temp.expect_error($q$update public.blast_campaigns set status = 'running' where id = 'e8270500-0000-4000-8000-000000000101'$q$,
  'campaign_archived');
select pg_temp.expect_error($q$update public.blast_campaigns set archived_at = now() where id = 'e8270500-0000-4000-8000-000000000107'$q$,
  'campaign_archive_must_use_rpc');

-- A Diretoria arquiva a pausada com histórico: o envio feito continua lá.
select pg_temp.act_as('e8270500-0000-4000-8000-000000000002');
select lives_ok($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000102', 'whatsapp', 'Teste antigo, ajustar depois')$q$,
  'the directorate archives a paused campaign');
select is((select status::text from public.blast_contacts where id = 'e8270500-0000-4000-8000-000000000202'), 'sent',
  'the send history is untouched');
select is((select payload->>'sentContacts' from public.eva_event_ledger where event_type = 'CAMPAIGN_ARCHIVED'
  and aggregate_id = 'e8270500-0000-4000-8000-000000000102'), '1', 'the ledger counts the sends kept');

-- Concluída, rodando ou com envio em andamento não arquiva.
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000103', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_status_not_allowed');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000104', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_status_not_allowed');
select pg_temp.expect_error($q$select public.eva_campaign_archive('e8270500-0000-4000-8000-000000000105', 'whatsapp', 'Limpeza da tela')$q$,
  'campaign_archive_sending_in_progress');

-- E-mail em rascunho também arquiva.
select is((public.eva_campaign_archive('e8270500-0000-4000-8000-000000000150', 'email', 'Rascunho sem uso')->>'kind'),
  'email', 'an email draft is archived');
select ok((select archived_at is not null from public.email_campaigns where id = 'e8270500-0000-4000-8000-000000000150'),
  'the email draft is marked archived');

-- Ritmo: só com a campanha parada e não arquivada.
select lives_ok($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000106', 120, '08:00', '20:00', array[6,1,2,2]::smallint[], 'Ritmo mais calmo')$q$,
  'the directorate changes the pace of a paused campaign');
select ok((select interval_seconds = 120 and send_window_start = '08:00' and send_window_end = '20:00'
  and send_weekdays = array[1,2,6]::smallint[] from public.blast_campaigns where id = 'e8270500-0000-4000-8000-000000000106'),
  'interval, window and days are saved (days deduplicated)');
select is((select count(*)::integer from public.eva_event_ledger where event_type = 'CAMPAIGN_PACE_CHANGED'
  and aggregate_id = 'e8270500-0000-4000-8000-000000000106'), 1, 'the pace change is in the ledger');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000104', 120, '08:00', '20:00', array[1]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_pace_requires_stopped');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000102', 120, '08:00', '20:00', array[1]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_archived');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000106', 5, '08:00', '20:00', array[1]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_pace_invalid_request');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000106', 120, '20:00', '08:00', array[1]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_pace_invalid_request');
select pg_temp.expect_error($q$select public.eva_campaign_set_pace('e8270500-0000-4000-8000-000000000106', 120, '08:00', '20:00', array[8]::smallint[], 'Ritmo mais calmo')$q$,
  'campaign_pace_invalid_request');

-- Público real: dos 3 pendentes, 1 pediu para sair.
select is((public.eva_campaign_audience_summary('e8270500-0000-4000-8000-000000000107')->>'pending')::integer, 3, 'three pending contacts');
select is((public.eva_campaign_audience_summary('e8270500-0000-4000-8000-000000000107')->>'blocked')::integer, 1, 'one is left out by the opt-out');
select is((public.eva_campaign_audience_summary('e8270500-0000-4000-8000-000000000107')->>'ready')::integer, 2, 'two will really be sent');
select is((public.eva_campaign_audience_summary('e8270500-0000-4000-8000-000000000107')->>'replied')::integer, 1, 'one reply counted');
select pg_temp.act_as('e8270500-0000-4000-8000-000000000004');
select pg_temp.expect_error($q$select public.eva_campaign_audience_summary('e8270500-0000-4000-8000-000000000107')$q$,
  'campaign_launch_access_denied');

-- Acentos: desfaz a dupla codificação e deixa o texto certo como está.
select pg_temp.act_as_maintenance();
select is(private.eva_fix_mojibake('PÃºblico empresarial'), 'Público empresarial', 'fixes "Ãº"');
select is(private.eva_fix_mojibake('Mobi B2C Â· MEIs ativos Â· Curitiba'), 'Mobi B2C · MEIs ativos · Curitiba', 'fixes "Â·"');
select is(private.eva_fix_mojibake('2026-07-29 â€” pÃºblico'), '2026-07-29 — público', 'fixes the long dash');
select is(private.eva_fix_mojibake('Público â€” pÃºblico'), 'Público — público', 'fixes mixed text');
select is(private.eva_fix_mojibake('EVA — NÃO INICIAR'), 'EVA — NÃO INICIAR', 'leaves correct text alone');
select is(private.eva_fix_mojibake('SÃO JOSÉ DOS PINHAIS'), 'SÃO JOSÉ DOS PINHAIS', 'leaves correct capitals alone');
select ok(private.eva_fix_mojibake(null) is null, 'null stays null');

select * from extensions.finish();
rollback;
