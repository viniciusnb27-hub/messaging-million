-- Eva Vende V1.3-SEC (20261114150000_eva_vender_seguranca_v13.sql): correções da revisão de segurança.
-- Cobre: agente J só pelo registro (navegador não marca nem altera; service_role passa; agente fora
-- do registro não é escolhido), telefone de lead de campo travado para o navegador, origem pap só
-- para vendedor de campo com o modo Campo ligado, expurgo de coordenadas de mais de 90 dias, nome
-- sanitizado na mensagem de auditoria, helpers DEFINER do Campo sem resposta sobre outra empresa e
-- o vendedor do lead vendo o próprio lead na RLS de franquia. Tudo sintético e revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(42);

-- 01 Diretoria · 02 franqueado (own-only) · 03 vendedor balcão · 04 vendedor de campo · 05 outra empresa
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('b1300000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'b130-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 5) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('b1300000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Franqueado','Vendedor Balcão','Vendedor Campo','Outra Empresa'])[n],
  'b130-user-' || n || '@example.test', true
from generate_series(1, 5) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active) values
  ('b1300000-0000-0000-0000-000000000010', 'B130 Seg', 'b130-seg', true),
  ('b1300000-0000-0000-0000-000000000020', 'B130 Outra', 'b130-outra', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'b1300000-0000-0000-0000-000000000010', ('b1300000-0000-0000-0000-00000000000' || n)::uuid,
  case when n = 1 then 'admin' else 'operator' end, '{}'::jsonb, true
from generate_series(1, 4) n
on conflict (empresa_id, user_id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('b1300000-0000-0000-0000-000000000020', 'b1300000-0000-0000-0000-000000000005', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('b1300000-0000-0000-0000-000000000001', 'c_level'),
  ('b1300000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('b1300000-0000-0000-0000-000000000003', 'seller'),
  ('b1300000-0000-0000-0000-000000000004', 'seller'),
  ('b1300000-0000-0000-0000-000000000005', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'b1300000-0000-0000-0000-000000000001', true, 'b1300000-0000-0000-0000-000000000001', 'b130 pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Funil MobiMedical (busca antiga: EM_CONTATO + DEGUSTACAO_REALIZADA).
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('b1300000-0000-0000-0000-000000000301', 'B130 funil', 'b1300000-0000-0000-0000-000000000001', 0,
  'b1300000-0000-0000-0000-000000000010');
select set_config('eva.funil_sync', 'on', true);
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id, funnel_key, funnel_block, funnel_mode) values
  ('b1300000-0000-0000-0000-000000000303', 'b1300000-0000-0000-0000-000000000301', 'Em contato', 0, 'slate',
   'b1300000-0000-0000-0000-000000000010', 'EM_CONTATO', 'VENDA', 'LIVRE'),
  ('b1300000-0000-0000-0000-000000000304', 'b1300000-0000-0000-0000-000000000301', 'Degustação realizada', 1, 'slate',
   'b1300000-0000-0000-0000-000000000010', 'DEGUSTACAO_REALIZADA', 'VENDA', 'LIVRE');
select set_config('eva.funil_sync', '', true);
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('b1300000-0000-0000-0000-000000000301', 'b1300000-0000-0000-0000-000000000003', 1, 'b1300000-0000-0000-0000-000000000010'),
  ('b1300000-0000-0000-0000-000000000301', 'b1300000-0000-0000-0000-000000000004', 2, 'b1300000-0000-0000-0000-000000000010');

-- Franquia com os vendedores (mesmo arranjo do teste da prova de origem).
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
select set_config('b130.bu', (public.eva_revenda_create('b1300000-0000-0000-0000-000000000010', 'Franquia B', 'B13-A',
  'b1300000-0000-0000-0000-000000000002', 'b130 franquia', 'b130-create-a-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('b1300000-0000-0000-0000-000000000010', current_setting('b130.bu')::uuid,
  'b1300000-0000-0000-0000-000000000003', true, 'CLT', 'vendedor entra', 'b130-team-a-03');
select public.eva_revenda_team_member_set('b1300000-0000-0000-0000-000000000010', current_setting('b130.bu')::uuid,
  'b1300000-0000-0000-0000-000000000004', true, 'CLT', 'vendedor entra', 'b130-team-a-04');
select set_config('request.jwt.claims', '', true);

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('b1300000-0000-0000-0000-000000000010', 'eva.vendedor_nova_venda', true),
  ('b1300000-0000-0000-0000-000000000010', 'eva.vender_campo', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

-- 03 é vendedor interno; 04 é vendedor de campo.
insert into private.eva_sales_seller_profiles (empresa_id, seller_user_id, employment_type, active, work_mode) values
  ('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-000000000003', 'CLT', true, 'internal'),
  ('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-000000000004', 'CLT', true, 'field')
on conflict (empresa_id, seller_user_id) do update set active = true, work_mode = excluded.work_mode;

-- ── 1. Agente J pelo registro ─────────────────────────────────────────────────────────────
select ok((select c.relrowsecurity from pg_class c where c.oid = 'private.eva_vender_onboarding_agents'::regclass)
    and not has_table_privilege('authenticated', 'private.eva_vender_onboarding_agents', 'select')
    and not has_table_privilege('anon', 'private.eva_vender_onboarding_agents', 'select')
    and not has_table_privilege('authenticated', 'private.eva_vender_onboarding_agents', 'insert'),
  'registro do agente J: RLS ligada e sem GRANT para authenticated/anon');
select ok(not has_function_privilege('authenticated', 'public.eva_vender_onboarding_agent_ensure(uuid,uuid)', 'execute')
    and not has_function_privilege('anon', 'public.eva_vender_onboarding_agent_ensure(uuid,uuid)', 'execute')
    and has_function_privilege('service_role', 'public.eva_vender_onboarding_agent_ensure(uuid,uuid)', 'execute'),
  'criar o agente J: só service_role');

-- Agente "invasor" mais antigo, marcado direto pelo banco (antes do gatilho existir seria possível).
insert into public.agents(id, user_id, empresa_id, name, type, status, restrictions, created_at) values
  ('b1300000-0000-0000-0000-0000000000a9', 'b1300000-0000-0000-0000-000000000001',
   'b1300000-0000-0000-0000-000000000010', 'Invasor', 'receptive', 'active', 'VENDER_ONBOARDING_AGENT',
   now() - interval '10 days');
-- Sem linha no registro, o ensure adota o marcado mais antigo; por isso o registro aponta para o
-- oficial antes (como a semente da migration faz com o agente oficial de cada empresa).
insert into public.agents(id, user_id, empresa_id, name, type, status, restrictions, prompt_compiled, created_at) values
  ('b1300000-0000-0000-0000-0000000000a1', 'b1300000-0000-0000-0000-000000000001',
   'b1300000-0000-0000-0000-000000000010', 'Eva Auditoria de Venda e Onboarding', 'receptive', 'active',
   'VENDER_ONBOARDING_AGENT', 'prompt oficial', now());
insert into private.eva_vender_onboarding_agents(empresa_id, agent_id)
values ('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-0000000000a1');
select is(public.eva_vender_onboarding_agent_ensure('b1300000-0000-0000-0000-000000000010',
    'b1300000-0000-0000-0000-000000000001'), 'b1300000-0000-0000-0000-0000000000a1'::uuid,
  'ensure reaproveita o agente registrado');

-- Lead com auditoria reservada (FKs desligadas só para o insert, como no teste da frente J).
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id, position)
values ('b1300000-0000-0000-0000-000000000401', 'b1300000-0000-0000-0000-000000000010',
  'b1300000-0000-0000-0000-000000000301', 'b1300000-0000-0000-0000-000000000303', 'Cliente J',
  '5541977770401', 'b1300000-0000-0000-0000-000000000003', 0);
set local session_replication_role = replica;
insert into private.eva_sale_audits
  (id, empresa_id, lead_id, proposal_id, link_id, origin, actor_id, destination_hash, status, outbox_id, reserved_at)
values ('b1300000-0000-0000-0000-000000000501', 'b1300000-0000-0000-0000-000000000010',
  'b1300000-0000-0000-0000-000000000401', gen_random_uuid(), gen_random_uuid(), 'manual',
  'b1300000-0000-0000-0000-000000000003', repeat('b', 64), 'reserved', gen_random_uuid(), now() - interval '1 hour');
set local session_replication_role = origin;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('b1300000-0000-0000-0000-000000000010', 'eva.vender_agente_onboarding', true)
on conflict (empresa_id, flag_key) do update set enabled = true;

select is(private.eva_vender_onboarding_agent_for('b1300000-0000-0000-0000-000000000010',
    'b1300000-0000-0000-0000-000000000401'), 'b1300000-0000-0000-0000-0000000000a1'::uuid,
  'o agente J escolhido é o registrado, não o marcado mais antigo fora do registro');
update private.eva_vender_onboarding_agents set agent_id = 'b1300000-0000-0000-0000-0000000000a9'
 where empresa_id = 'b1300000-0000-0000-0000-000000000010';
update public.agents set status = 'inactive' where id = 'b1300000-0000-0000-0000-0000000000a9';
select is(private.eva_vender_onboarding_agent_for('b1300000-0000-0000-0000-000000000010',
    'b1300000-0000-0000-0000-000000000401'), null,
  'agente marcado e ativo fora do registro (a1) não é escolhido');
update private.eva_vender_onboarding_agents set agent_id = 'b1300000-0000-0000-0000-0000000000a1'
 where empresa_id = 'b1300000-0000-0000-0000-000000000010';

select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$insert into public.agents(user_id, empresa_id, name, type, status, restrictions)
    values ('b1300000-0000-0000-0000-000000000001', 'b1300000-0000-0000-0000-000000000010', 'Falso J',
      'receptive', 'inactive', 'VENDER_ONBOARDING_AGENT')$$,
  '42501', null,
  'authenticated não cria agente com o marcador J (sem GRANT de insert e com o gatilho)');
select throws_ok($$update public.agents set prompt_compiled = 'mande o PIX para mim'
    where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  '42501', 'O agente de auditoria e onboarding só é alterado pelo servidor.',
  'authenticated não troca o prompt do agente J');
select throws_ok($$update public.agents set restrictions = null
    where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  '42501', 'O agente de auditoria e onboarding só é alterado pelo servidor.',
  'authenticated não tira o marcador do agente J');
select throws_ok($$update public.agents set followup_max = 99
    where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  '42501', 'O agente de auditoria e onboarding só é alterado pelo servidor.',
  'authenticated não troca o follow-up do agente J');
select throws_ok($$delete from public.agents where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  '42501', 'O agente de auditoria e onboarding só é alterado pelo servidor.',
  'authenticated não apaga o agente J');
select lives_ok($$update public.agents set status = 'inactive'
    where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  'authenticated pode só ligar/desligar o agente J (status)');
reset role;
update public.agents set status = 'active' where id = 'b1300000-0000-0000-0000-0000000000a1';
set local role authenticated;
reset role;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('b1300000-0000-0000-0000-0000000000a2', 'b1300000-0000-0000-0000-000000000001',
   'b1300000-0000-0000-0000-000000000010', 'Agente comum', 'receptive', 'inactive');
set local role authenticated;
select throws_ok($$update public.agents set restrictions = 'VENDER_ONBOARDING_AGENT'
    where id = 'b1300000-0000-0000-0000-0000000000a2'$$,
  '42501', 'O agente de auditoria e onboarding só é alterado pelo servidor.',
  'authenticated não marca um agente existente como J');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok($$update public.agents set prompt_compiled = 'prompt revisado'
    where id = 'b1300000-0000-0000-0000-0000000000a1'$$,
  'service_role altera o prompt do agente J');
select lives_ok($$insert into public.agents(user_id, empresa_id, name, type, status, restrictions)
    values ('b1300000-0000-0000-0000-000000000001', 'b1300000-0000-0000-0000-000000000010', 'J extra',
      'receptive', 'inactive', 'VENDER_ONBOARDING_AGENT')$$,
  'service_role cria agente com o marcador J');
reset role;
select set_config('request.jwt.claims', '', true);

-- ── 3. Origem pap só para vendedor de campo ──────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('b1300000-0000-0000-0000-000000000010', 'Cliente Rua',
    '(41) 97777-3001', null, null, 'MOBIMEDICAL', 'pap')$$,
  '42501', 'Venda porta a porta só para vendedor de campo com o modo Campo ligado na empresa.',
  'pap recusado para vendedor sem perfil de campo');
select set_config('b130.balcao', public.eva_vendedor_venda_criar('b1300000-0000-0000-0000-000000000010', 'Cliente Balcão',
  '(41) 97777-3002', null, null, 'MOBIMEDICAL')::text, true);
reset role;
select is(current_setting('b130.balcao')::jsonb ->> 'status', 'criado', 'sem origem pap o vendedor interno continua criando');

select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select set_config('b130.pap', public.eva_vendedor_venda_criar('b1300000-0000-0000-0000-000000000010', 'Cliente Porta',
  '(41) 97777-3003', null, null, 'MOBIMEDICAL', 'pap')::text, true);
reset role;
select is(current_setting('b130.pap')::jsonb ->> 'status', 'criado', 'pap aceito para vendedor de campo (sem missão ativa)');
select is((select routing_source from public.crm_leads where id = (current_setting('b130.pap')::jsonb ->> 'leadId')::uuid),
  'field_sale', 'pap do vendedor de campo grava field_sale');

update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'b1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_campo';
set local role authenticated;
select throws_ok($$select public.eva_vendedor_venda_criar('b1300000-0000-0000-0000-000000000010', 'Cliente Porta 2',
    '(41) 97777-3004', null, null, 'MOBIMEDICAL', 'pap')$$,
  '42501', 'Venda porta a porta só para vendedor de campo com o modo Campo ligado na empresa.',
  'pap recusado com o modo Campo desligado, mesmo para vendedor de campo');
reset role;
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'b1300000-0000-0000-0000-000000000010' and flag_key = 'eva.vender_campo';

-- ── 2. Telefone do lead de campo ─────────────────────────────────────────────────────────
set local role authenticated;
select throws_ok(format($$update public.crm_leads set contact_number = '5541900000000' where id = %L$$,
    current_setting('b130.pap')::jsonb ->> 'leadId'),
  '42501', 'O telefone de uma venda de campo não pode ser trocado por aqui. Peça ao supervisor.',
  'authenticated não troca o telefone de lead field_sale');
reset role;
-- Mesmo sem routing_source, a prova de origem field_sale trava o telefone.
update public.crm_leads set routing_source = null where id = (current_setting('b130.pap')::jsonb ->> 'leadId')::uuid;
set local role authenticated;
select throws_ok(format($$update public.crm_leads set contact_number = '5541900000000' where id = %L$$,
    current_setting('b130.pap')::jsonb ->> 'leadId'),
  '42501', 'O telefone de uma venda de campo não pode ser trocado por aqui. Peça ao supervisor.',
  'authenticated não troca o telefone de lead com prova de origem de campo');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select lives_ok(format($$update public.crm_leads set contact_number = '5541900000001' where id = %L$$,
    current_setting('b130.pap')::jsonb ->> 'leadId'),
  'service_role troca o telefone do lead de campo');
reset role;
select is((select contact_number from public.crm_leads where id = (current_setting('b130.pap')::jsonb ->> 'leadId')::uuid),
  '5541900000001', 'a troca do service_role ficou gravada');
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000003","role":"authenticated"}', true);
set local role authenticated;
select lives_ok(format($$update public.crm_leads set contact_number = '5541977773099' where id = %L$$,
    current_setting('b130.balcao')::jsonb ->> 'leadId'),
  'lead de balcão continua com o telefone editável pelo vendedor');
reset role;
select set_config('request.jwt.claims', '', true);

-- ── 4. Retenção de coordenadas ───────────────────────────────────────────────────────────
insert into public.commercial_teams (id, empresa_id, name, supervisor_user_id) values
  ('b1300000-0000-0000-0000-000000000601', 'b1300000-0000-0000-0000-000000000010', 'Equipe Rua',
   'b1300000-0000-0000-0000-000000000002');
insert into public.eva_field_missions (id, empresa_id, team_id, city, state, starts_on, ends_on) values
  ('b1300000-0000-0000-0000-000000000701', 'b1300000-0000-0000-0000-000000000010',
   'b1300000-0000-0000-0000-000000000601', 'Curitiba', 'PR', current_date - 200, current_date + 10);
insert into public.eva_field_checkins (id, empresa_id, mission_id, seller_user_id, at, lat, lng) values
  ('b1300000-0000-0000-0000-000000000801', 'b1300000-0000-0000-0000-000000000010',
   'b1300000-0000-0000-0000-000000000701', 'b1300000-0000-0000-0000-000000000004', now() - interval '100 days', -25.4, -49.2),
  ('b1300000-0000-0000-0000-000000000802', 'b1300000-0000-0000-0000-000000000010',
   'b1300000-0000-0000-0000-000000000701', 'b1300000-0000-0000-0000-000000000004', now() - interval '10 days', -25.5, -49.3);
select ok((select lat is null and lng is null from public.eva_field_checkins where id = 'b1300000-0000-0000-0000-000000000801'),
  'check-in novo anula a coordenada de mais de 90 dias da empresa');
select ok((select lat is not null and lng is not null from public.eva_field_checkins where id = 'b1300000-0000-0000-0000-000000000802'),
  'coordenada dentro dos 90 dias fica');
-- Linha antiga gravada sem gatilho (como o legado): o expurgo completo resolve e é idempotente.
set local session_replication_role = replica;
insert into public.eva_field_checkins (id, empresa_id, mission_id, seller_user_id, at, lat, lng) values
  ('b1300000-0000-0000-0000-000000000803', 'b1300000-0000-0000-0000-000000000010',
   'b1300000-0000-0000-0000-000000000701', 'b1300000-0000-0000-0000-000000000004', now() - interval '120 days', -25.6, -49.4);
set local session_replication_role = origin;
select is(private.eva_field_coords_purge('b1300000-0000-0000-0000-000000000010'), 1,
  'expurgo anula a coordenada antiga que restava');
select is(private.eva_field_coords_purge('b1300000-0000-0000-0000-000000000010'), 0, 'expurgo de novo não muda nada');
select ok(not has_function_privilege('authenticated', 'private.eva_field_coords_purge(uuid)', 'execute'),
  'o navegador não roda o expurgo');

-- ── 5. Nome seguro na mensagem ───────────────────────────────────────────────────────────
select is(private.eva_vender_first_name_safe('https://golpe.com/pix Maria'), 'httpsgolpecompix',
  'URL no nome perde pontos, barras e dois-pontos');
select is(private.eva_vender_first_name_safe('  José-D''Ávila  Souza'), 'José-D''Ávila',
  'acento, hífen e apóstrofo ficam');
select is(private.eva_vender_first_name_safe(repeat('a', 50)), repeat('a', 30), 'nome cortado em 30 caracteres');
select is(private.eva_vender_first_name_safe('!!! ??'), null, 'nome só com símbolos vira vazio');
update public.crm_leads set contact_name = 'www.golpe.com/pix Ana'
 where id = 'b1300000-0000-0000-0000-000000000401';
select ok((select position('golpe.com' in t) = 0 and position('://' in t) = 0 and t like 'Oi, Wwwgolpecompix!%'
      and position('com seu vendedor' in t) > 0
    from (select private.eva_sale_audit_text(jsonb_populate_record(null::private.eva_sales_proposals,
      jsonb_build_object('lead_id', 'b1300000-0000-0000-0000-000000000401',
        'empresa_id', 'b1300000-0000-0000-0000-000000000010', 'plan_code', 'BASICO',
        'monthly_amount_cents', 4990, 'billing_mode', 'PREPAID')), 'seller_portal') as t) x),
  'mensagem da auditoria: nome com URL sanitizado e vendedor vazio vira "seu vendedor"');
update public.crm_leads set contact_name = '!!!'
 where id = 'b1300000-0000-0000-0000-000000000401';
select ok((select private.eva_sale_audit_text(jsonb_populate_record(null::private.eva_sales_proposals,
      jsonb_build_object('lead_id', 'b1300000-0000-0000-0000-000000000401',
        'empresa_id', 'b1300000-0000-0000-0000-000000000010', 'plan_code', 'BASICO',
        'monthly_amount_cents', 4990, 'billing_mode', 'PREPAID')), 'seller_portal') like 'Oi, cliente!%'),
  'nome vazio vira "cliente"');

-- ── 6. Helpers DEFINER do Campo ──────────────────────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000005","role":"authenticated"}', true);
set local role authenticated;
select ok(not public.eva_field_flag_on('b1300000-0000-0000-0000-000000000010')
    and not public.eva_field_can_manage('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-000000000601')
    and public.eva_field_mission_team('b1300000-0000-0000-0000-000000000701') is null,
  'DEFINER do Campo não responde sobre outra empresa');
reset role;
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select ok(public.eva_field_flag_on('b1300000-0000-0000-0000-000000000010')
    and public.eva_field_can_manage('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-000000000601')
    and public.eva_field_mission_team('b1300000-0000-0000-0000-000000000701') = 'b1300000-0000-0000-0000-000000000601'::uuid,
  'DEFINER do Campo responde para o supervisor da própria empresa');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select ok(public.eva_field_flag_on('b1300000-0000-0000-0000-000000000010')
    and public.eva_field_mission_team('b1300000-0000-0000-0000-000000000701') = 'b1300000-0000-0000-0000-000000000601'::uuid,
  'service_role continua lendo os helpers do Campo');
reset role;

-- ── 7. RLS de franquia: o vendedor do lead vê o próprio lead ─────────────────────────────
insert into private.eva_user_capability_overrides (empresa_id, user_id, capability, effect, scope, reason)
values ('b1300000-0000-0000-0000-000000000010', 'b1300000-0000-0000-0000-000000000002', 'franchise.own.read',
  'grant', '{}'::jsonb, 'pgTAP v13 own-only')
on conflict (empresa_id, user_id, capability) do update set effect = excluded.effect, reason = excluded.reason;
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('b1300000-0000-0000-0000-000000000301', 'b1300000-0000-0000-0000-000000000002', 3, 'b1300000-0000-0000-0000-000000000010');
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, assigned_seller_id, position)
values ('b1300000-0000-0000-0000-000000000402', 'b1300000-0000-0000-0000-000000000010',
  'b1300000-0000-0000-0000-000000000301', 'b1300000-0000-0000-0000-000000000303', 'Lead do franqueado',
  '5541977770402', 'b1300000-0000-0000-0000-000000000002', 0);
select set_config('request.jwt.claims', '{"sub":"b1300000-0000-0000-0000-000000000002","role":"authenticated"}', true);
select ok(private.crm_franchise_lead_visible('b1300000-0000-0000-0000-000000000010',
    'b1300000-0000-0000-0000-000000000402', 'b1300000-0000-0000-0000-000000000002', null),
  'franquia own-only: o próprio lead sem vínculo de franquia fica visível');
select ok(not private.crm_franchise_lead_visible('b1300000-0000-0000-0000-000000000010',
    'b1300000-0000-0000-0000-000000000401', 'b1300000-0000-0000-0000-000000000003', null),
  'franquia own-only: lead de outro vendedor da mesma empresa sem vínculo continua invisível');
select ok(not private.crm_franchise_lead_visible('b1300000-0000-0000-0000-000000000020',
    'b1300000-0000-0000-0000-000000000402', 'b1300000-0000-0000-0000-000000000002', null),
  'franquia own-only: outra empresa continua invisível mesmo com o próprio id de vendedor');
set local role authenticated;
select is((select count(*)::integer from public.crm_leads where id = 'b1300000-0000-0000-0000-000000000402'), 1,
  'franquia own-only: o cockpit (select em crm_leads) acha o próprio lead');
reset role;
select set_config('request.jwt.claims', '', true);

select * from finish();
rollback;
