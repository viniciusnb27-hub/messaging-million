-- 20261101150000: origem DISPARO/EMAIL, custo mensal do canal e CAC no eva_roas_report.
-- Synthetic only; no provider call. Everything rolls back.
begin;

create extension if not exists pgtap with schema extensions;
select plan(15);

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('0c000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'canal-admin@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('0c000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'canal-op@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now()),
  ('0c000000-0000-4000-8000-000000000003', '00000000-0000-0000-0000-000000000000', 'authenticated', 'authenticated', 'canal-fora@example.test', 'not-used', now(), '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('0c000000-0000-4000-8000-000000000001', 'Canal Admin', 'canal-admin@example.test', true),
  ('0c000000-0000-4000-8000-000000000002', 'Canal Op', 'canal-op@example.test', true),
  ('0c000000-0000-4000-8000-000000000003', 'Canal Fora', 'canal-fora@example.test', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('0c000000-0000-4000-8000-000000000010', 'Canal custo tenant', 'canal-custo-tenant', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000001', 'admin', '{}'::jsonb, true),
  ('0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000002', 'operator', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = excluded.active;

-- Fixtures sem FK nem gatilho (replica); o que está em teste roda em origin logo abaixo.
set local session_replication_role = replica;
insert into public.pipelines(id, name, owner_id, position, empresa_id)
values ('0c000000-0000-4000-8000-000000000301', 'Canal pipeline', '0c000000-0000-4000-8000-000000000001', 0, '0c000000-0000-4000-8000-000000000010');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id)
values ('0c000000-0000-4000-8000-000000000302', '0c000000-0000-4000-8000-000000000301', 'New', 0, 'slate', '0c000000-0000-4000-8000-000000000010');
insert into public.agents(id, user_id, empresa_id, name, type, status)
values ('0c000000-0000-4000-8000-000000000601', '0c000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000010', 'Canal agente', 'prospecting', 'active');
insert into public.conversations (id, agent_id, contact_number, empresa_id, campaign_id) values
  ('0c000000-0000-4000-8000-000000000501', '0c000000-0000-4000-8000-000000000601', '5541900000001', '0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000701'),
  ('0c000000-0000-4000-8000-000000000502', '0c000000-0000-4000-8000-000000000601', '5541900000002', '0c000000-0000-4000-8000-000000000010', null);
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, conversation_id, primary_email, lifecycle_status) values
  ('0c000000-0000-4000-8000-000000000401', '0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000301', '0c000000-0000-4000-8000-000000000302', 'Lead disparo', '0c000000-0000-4000-8000-000000000501', null, 'active'),
  ('0c000000-0000-4000-8000-000000000402', '0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000301', '0c000000-0000-4000-8000-000000000302', 'Lead sem campanha', '0c000000-0000-4000-8000-000000000502', null, 'active'),
  ('0c000000-0000-4000-8000-000000000403', '0c000000-0000-4000-8000-000000000010', '0c000000-0000-4000-8000-000000000301', '0c000000-0000-4000-8000-000000000302', 'Lead e-mail', null, 'clique@example.test', 'active');
insert into public.email_campaigns(id, user_id, empresa_id, name, category, topic, status, subject_template, html_template) values
  ('0c000000-0000-4000-8000-000000000801', '0c000000-0000-4000-8000-000000000001', '0c000000-0000-4000-8000-000000000010', 'Campanha e-mail', 'marketing', 'marketing', 'draft', 'Assunto', '<p>Oi</p>');
set local session_replication_role = origin;

select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.origem_canal_disparo_email'),
  false, 'flag nasce desligada');
select is((select relrowsecurity from pg_class where oid = 'private.eva_channel_costs'::regclass),
  true, 'RLS ligada no custo de canal');

-- Flag desligada: a primeira resposta não grava origem.
insert into public.messages (conversation_id, role, content)
values ('0c000000-0000-4000-8000-000000000501', 'user', 'oi');
select is((select count(*) from public.crm_lead_origins where lead_id = '0c000000-0000-4000-8000-000000000401'),
  0::bigint, 'flag desligada: nenhuma origem gravada');

-- Flag ligada (some no rollback): a próxima primeira resposta vale; conversa nova.
update private.eva_feature_flag_defaults set enabled = true where flag_key = 'eva.origem_canal_disparo_email';
delete from public.messages where conversation_id = '0c000000-0000-4000-8000-000000000501';
insert into public.messages (conversation_id, role, content)
values ('0c000000-0000-4000-8000-000000000501', 'assistant', 'olá'),
       ('0c000000-0000-4000-8000-000000000501', 'user', 'quero saber mais');
select is((select count(*) from public.crm_lead_origins
            where lead_id = '0c000000-0000-4000-8000-000000000401'
              and source = 'disparo' and attribution->>'channel' = 'DISPARO'
              and campaign_id = '0c000000-0000-4000-8000-000000000701'),
  1::bigint, 'primeira resposta grava origem DISPARO com a campanha');
insert into public.messages (conversation_id, role, content)
values ('0c000000-0000-4000-8000-000000000501', 'user', 'segunda resposta');
select is((select count(*) from public.crm_lead_origins where lead_id = '0c000000-0000-4000-8000-000000000401'),
  1::bigint, 'segunda resposta não duplica a origem');
insert into public.messages (conversation_id, role, content)
values ('0c000000-0000-4000-8000-000000000502', 'user', 'oi sem campanha');
select is((select count(*) from public.crm_lead_origins where lead_id = '0c000000-0000-4000-8000-000000000402'),
  0::bigint, 'conversa fora de campanha não grava origem');

-- Clique no e-mail: só service_role; idempotente.
select set_config('request.jwt.claims', '{"sub":"0c000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_origin_register_email_click('0c000000-0000-4000-8000-000000000801', null, 'clique@example.test')$$,
  '42501', null, 'registro de clique recusa usuário comum');
reset role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is((public.eva_origin_register_email_click('0c000000-0000-4000-8000-000000000801', null, 'Clique@Example.test')->>'registered')::boolean,
  true, 'clique acha o lead pelo e-mail e grava a origem EMAIL');
select is((public.eva_origin_register_email_click('0c000000-0000-4000-8000-000000000801', null, 'clique@example.test')->>'registered')::boolean,
  false, 'segundo clique não duplica');
reset role;
select is((select count(*) from public.crm_lead_origins
            where lead_id = '0c000000-0000-4000-8000-000000000403' and attribution->>'channel' = 'EMAIL'),
  1::bigint, 'origem EMAIL gravada uma vez');

-- Setter da Diretoria.
select set_config('request.jwt.claims', '{"sub":"0c000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_channel_costs_set('0c000000-0000-4000-8000-000000000010', 'DISPARO', current_date, 1000)$$,
  '42501', null, 'operador não define custo de canal');
reset role;
select set_config('request.jwt.claims', '{"sub":"0c000000-0000-4000-8000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(
  $$select public.eva_channel_costs_set('0c000000-0000-4000-8000-000000000010', 'ANUNCIO_META', current_date, 1000)$$,
  '22023', null, 'canal fora de DISPARO/EMAIL é recusado');
select public.eva_channel_costs_set('0c000000-0000-4000-8000-000000000010', 'DISPARO', current_date, 3100);
select public.eva_channel_costs_set('0c000000-0000-4000-8000-000000000010', 'EMAIL', current_date, 500);

-- Relatório do mês inteiro: custo do canal rateado pelos leads (sem venda no período).
create function pg_temp.cost_of(p_channel text) returns bigint language sql as $$
  select coalesce(sum((r->>'channel_cost_cents')::bigint), 0)
    from jsonb_array_elements(public.eva_roas_report('0c000000-0000-4000-8000-000000000010',
      date_trunc('month', current_date)::date,
      (date_trunc('month', current_date) + interval '1 month')::date - 1)->'rows') r
   where r->>'channel' = p_channel
$$;
select is(pg_temp.cost_of('DISPARO'), 3100::bigint, 'relatório traz o custo mensal do disparo');
select is(pg_temp.cost_of('EMAIL'), 500::bigint, 'custo mensal do e-mail rateado no canal EMAIL');
select set_config('request.jwt.claims', '{"sub":"0c000000-0000-4000-8000-000000000003","role":"authenticated"}', true);
select is(public.eva_channel_cost_in_period('0c000000-0000-4000-8000-000000000010', 'DISPARO', date_trunc('month', current_date)::date, (date_trunc('month', current_date) + interval '1 month')::date - 1),
  0::bigint, 'usuário de outra empresa recebe 0 no custo do canal');
reset role;

select * from finish();
rollback;
