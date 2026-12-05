-- 20261029450000_eva_supervisor_flow (W7): Agente Supervisor do Flow.
-- Fixtures sintéticas, desfeitas no rollback; nenhum envio, nenhuma chamada externa.
-- O status do cliente é simulado (public.eva_client_status_resolve trocada só dentro da transação).
-- Cobre: contrato de segurança, o catálogo, cada checagem com fixture, a rodada (alertas
-- idempotentes, resolução sozinha), a correção de 1 clique, a auto-correção atrás da flag, ignorar,
-- limites, a conciliação reaproveitada e o resumo diário.
begin;
create extension if not exists pgtap with schema extensions;
select no_plan();

-- ── Fixtures ──────────────────────────────────────────────────────────────────────────────
insert into auth.users (id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at) values
  ('b7100000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000','authenticated','authenticated','sup-dir@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now()),
  ('b7100000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000','authenticated','authenticated','sup-fora@example.test','not-used',now(),'{"provider":"email"}','{}'::jsonb,now(),now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active) values
  ('b7100000-0000-4000-8000-000000000001','Sup Diretoria','sup-dir@example.test',true),
  ('b7100000-0000-4000-8000-000000000002','Sup Fora','sup-fora@example.test',true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('b7200000-0000-4000-8000-000000000001','Supervisor Tenant','sup-tenant',true),
  ('b7200000-0000-4000-8000-000000000002','Supervisor Outro','sup-outro',true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active) values
  ('b7200000-0000-4000-8000-000000000001','b7100000-0000-4000-8000-000000000001','admin','{}'::jsonb,true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('b7100000-0000-4000-8000-000000000001','c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true,'b7100000-0000-4000-8000-000000000001',true,'b7100000-0000-4000-8000-000000000001','supervisor pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

insert into public.pipelines(id, name, owner_id, empresa_id) values
  ('b7300000-0000-4000-8000-000000000001','Comercial supervisor','b7100000-0000-4000-8000-000000000001','b7200000-0000-4000-8000-000000000001'),
  ('b7300000-0000-4000-8000-000000000002','Comercial outro','b7100000-0000-4000-8000-000000000001','b7200000-0000-4000-8000-000000000002');
select private.eva_funil_instalar('b7300000-0000-4000-8000-000000000001');
select private.eva_funil_instalar('b7300000-0000-4000-8000-000000000002');

insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('b7400000-0000-4000-8000-000000000001','b7100000-0000-4000-8000-000000000001',
   'b7200000-0000-4000-8000-000000000001','Agente Supervisor','receptive','active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('b7400000-0000-4000-8000-000000000002','b7100000-0000-4000-8000-000000000001',
   'Chip Supervisor','sup-a','uazapi','connected','5541900007001');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('b7900000-0000-4000-8000-000000000010','b7400000-0000-4000-8000-000000000001','b7400000-0000-4000-8000-000000000002',
   'b7200000-0000-4000-8000-000000000001','5541900000010','active',now()),
  ('b7900000-0000-4000-8000-000000000011','b7400000-0000-4000-8000-000000000001','b7400000-0000-4000-8000-000000000002',
   'b7200000-0000-4000-8000-000000000001','5541900000011','active',now()),
  ('b7900000-0000-4000-8000-000000000004','b7400000-0000-4000-8000-000000000001','b7400000-0000-4000-8000-000000000002',
   'b7200000-0000-4000-8000-000000000001','5541900000004','active',now() - interval '100 hours');

-- Status simulado por lead (e desde quando).
create table public.sup_teste_status(client_id uuid primary key, status text not null, since timestamptz);
create or replace function public.eva_client_status_resolve(p_empresa uuid, p_client_id uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status', coalesce(t.status, 'OPORTUNIDADE'), 'statusSince', t.since)
    from (select 1) one left join public.sup_teste_status t on t.client_id = p_client_id
$$;

create function pg_temp.lead(n integer) returns uuid language sql immutable as $$
  select ('b7500000-0000-4000-8000-0000000000'||lpad(n::text,2,'0'))::uuid $$;
create function pg_temp.stage(k text) returns uuid language sql as $$
  select id from public.pipeline_stages where pipeline_id='b7300000-0000-4000-8000-000000000001' and funnel_key=k $$;
create function pg_temp.etapa(n integer) returns text language sql as $$
  select s.funnel_key from public.crm_leads l join public.pipeline_stages s on s.id=l.stage_id where l.id=pg_temp.lead(n) $$;
create function pg_temp.st(n integer, s text, p_since timestamptz default now() - interval '5 days') returns void language sql as $$
  insert into public.sup_teste_status values(pg_temp.lead(n), s, p_since)
  on conflict(client_id) do update set status=excluded.status, since=excluded.since $$;
create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.sem_jwt() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
-- Achados de uma checagem para a empresa do teste (como o tick chamaria).
create function pg_temp.achados(p_fn text, p_key text) returns table(lead_id uuid, ref_id uuid, evidence jsonb)
language plpgsql as $$ begin
  return query execute format('select f.lead_id, f.ref_id, f.evidence from private.%I($1,$2,$3) f where f.check_key=$4', p_fn)
    using 'b7200000-0000-4000-8000-000000000001'::uuid, now(), 1500, p_key;
end; $$;


create function pg_temp.mk(n integer, etapa text, fone text, conv uuid default null, seller uuid default null,
  seller_at timestamptz default null, owner text default null, criado timestamptz default null,
  atualizado timestamptz default null) returns void language sql as $$
  insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, conversation_id,
    assigned_seller_id, seller_assigned_at, operational_owner, created_at, updated_at)
  values (pg_temp.lead(n), 'b7200000-0000-4000-8000-000000000001', 'b7300000-0000-4000-8000-000000000001',
    pg_temp.stage(etapa), 'Sintético '||n, fone, conv, seller, seller_at, owner,
    coalesce(criado, now() - interval '1 hour'), coalesce(atualizado, now())) $$;

-- Leads (sem os gatilhos do funil, para montar estados errados de propósito).
set local session_replication_role = replica;
select pg_temp.mk(1,  'NOVO_LEAD',      '5541900000001');
select pg_temp.mk(2,  'CLIENTE_ATIVO',  '5541900000002');
select pg_temp.mk(3,  'QUALIFICADO',    '5541900000003');
select pg_temp.mk(4,  'EM_CONTATO',     '5541900000004', conv => 'b7900000-0000-4000-8000-000000000004', criado => now() - interval '200 hours', atualizado => now() - interval '100 hours');
select pg_temp.mk(5,  'PROPOSTA',       '5541900000005');
select pg_temp.mk(6,  'EM_CONTATO',     '5541900000006', seller => 'b7100000-0000-4000-8000-000000000001', seller_at => now() - interval '10 hours');
select pg_temp.mk(7,  'EM_CONTATO',     '5541900000007', owner => 'UNASSIGNED', criado => now() - interval '5 hours');
select pg_temp.mk(8,  'EM_CONTATO',     '5541988880008', owner => 'EVA', criado => now() - interval '2 days');
select pg_temp.mk(9,  'EM_CONTATO',     '(41) 98888-0008', owner => 'EVA', criado => now() - interval '1 day');
select pg_temp.mk(10, 'CANCELADO',      '5541900000010', conv => 'b7900000-0000-4000-8000-000000000010');
select pg_temp.mk(11, 'PERDIDO',        '5541900000011', conv => 'b7900000-0000-4000-8000-000000000011');
select pg_temp.mk(12, 'CANCELADO',      '5541900000012');
select pg_temp.mk(13, 'SUSPENSO',       '5541900000013');
select pg_temp.mk(14, 'CLIENTE_ATIVO',  '5541900000014');
-- Parado há 100 horas, mas com próxima ação marcada para amanhã: não é "parado".
select pg_temp.mk(15, 'EM_CONTATO',     '5541900000015', criado => now() - interval '200 hours', atualizado => now() - interval '100 hours');
update public.crm_leads set next_action_at = now() + interval '1 day' where id = pg_temp.lead(15);
-- Lead de outra empresa: nunca aparece nas checagens desta.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, contact_number, updated_at)
select 'b7500000-0000-4000-8000-000000000099', 'b7200000-0000-4000-8000-000000000002', 'b7300000-0000-4000-8000-000000000002',
       s.id, 'Sintético outro', '5541900000001', now() - interval '500 hours'
  from public.pipeline_stages s where s.pipeline_id = 'b7300000-0000-4000-8000-000000000002' and s.funnel_key = 'EM_CONTATO';

-- Financeiro e LSX (leads 12, 13 e 14).
insert into public.eva_finance_customers(id, empresa_id, person_kind, legal_name, phone, legacy_source, legacy_id, source_lead_id) values
  ('b7600000-0000-4000-8000-000000000012','b7200000-0000-4000-8000-000000000001','person','Cliente Doze','5541988887012','sup','c12',pg_temp.lead(12)),
  ('b7600000-0000-4000-8000-000000000014','b7200000-0000-4000-8000-000000000001','person','Cliente Catorze','5541988887014','sup','c14',pg_temp.lead(14));
insert into public.eva_finance_contracts(id, empresa_id, customer_id, contract_number, status, gross_amount_cents,
  legacy_source, legacy_id, business_unit_id, commercial_snapshot, cancelled_at, activated_at) values
  ('b7700000-0000-4000-8000-000000000012','b7200000-0000-4000-8000-000000000001','b7600000-0000-4000-8000-000000000012','SUP-12','cancelled',3990,'sup','k12',
   null,'{"patientPlan":{"totalLives":1}}','2026-10-01','2026-09-01'),
  ('b7700000-0000-4000-8000-000000000014','b7200000-0000-4000-8000-000000000001','b7600000-0000-4000-8000-000000000014','SUP-14','active',3990,'sup','k14',
   null,'{"patientPlan":{"totalLives":1}}',null,'2026-09-01');
insert into public.eva_finance_installments(id, empresa_id, contract_id, installment_number, due_date, amount_cents, status,
  legacy_source, legacy_id, external_charge_id) values
  ('b7800000-0000-4000-8000-000000000012','b7200000-0000-4000-8000-000000000001','b7700000-0000-4000-8000-000000000012',2,
   (now() at time zone 'America/Sao_Paulo')::date + 5,3990,'pending','sup','i12','pay_sup_live'),
  ('b7800000-0000-4000-8000-000000000014','b7200000-0000-4000-8000-000000000001','b7700000-0000-4000-8000-000000000014',3,
   (now() at time zone 'America/Sao_Paulo')::date + 20,3990,'pending','sup','i14',null);
insert into public.eva_finance_payments(id, empresa_id, installment_id, provider, provider_payment_id, status, amount_cents, paid_at) values
  ('b7a00000-0000-4000-8000-000000000014','b7200000-0000-4000-8000-000000000001','b7800000-0000-4000-8000-000000000014','fixture','sup-p14','confirmed',3990,now() - interval '3 hours');
insert into public.eva_clinic_provider_bindings(empresa_id, product_id, client_id, provider_key, provider_client_ref_hash, status) values
  ('b7200000-0000-4000-8000-000000000001',gen_random_uuid(),pg_temp.lead(13),'MOBIMEDICAL',repeat('b',64),'ACTIVE');
set local session_replication_role = origin;

-- Status simulados.
select pg_temp.st(1, 'PAGANTE'); select pg_temp.st(2, 'PAGANTE');
select pg_temp.st(10, 'CANCELADO'); select pg_temp.st(12, 'CANCELADO');
select pg_temp.st(13, 'SUSPENSO', now() - interval '3 days');
select pg_temp.st(14, 'PAGANTE', now() - interval '3 days');

-- Mensagens na fila: uma para o cancelado e uma para quem pediu SAIR.
insert into public.crm_contact_suppressions(empresa_id, lead_id, channel, reason, source, active, created_at) values
  ('b7200000-0000-4000-8000-000000000001', pg_temp.lead(11), 'whatsapp', 'SAIR pgTAP', 'pgtap', true, now() - interval '3 days');
insert into public.message_delivery_outbox(conversation_id, agent_id, device_id, source, content, status) values
  ('b7900000-0000-4000-8000-000000000010','b7400000-0000-4000-8000-000000000001','b7400000-0000-4000-8000-000000000002','followup','mensagem sintética','pending'),
  ('b7900000-0000-4000-8000-000000000011','b7400000-0000-4000-8000-000000000001','b7400000-0000-4000-8000-000000000002','agent','mensagem sintética','pending');

-- ── Contrato de segurança ─────────────────────────────────────────────────────────────────
select is(
  (select string_agg(flag_key||'='||enabled, ',' order by flag_key) from private.eva_feature_flag_defaults
    where flag_key in ('eva.supervisor_checagens','eva.supervisor_autocorrecao','eva.supervisor_resumo_ia')),
  'eva.supervisor_autocorrecao=false,eva.supervisor_checagens=false,eva.supervisor_resumo_ia=false',
  'as três flags do Supervisor nascem desligadas');
select ok((select bool_and(p.prosecdef and p.proconfig = array['search_path=""']) from pg_proc p
  where p.oid in ('public.eva_supervisor_tick(integer,timestamptz)'::regprocedure,
    'public.eva_supervisor_problemas(uuid,uuid,text,integer)'::regprocedure,
    'public.eva_supervisor_resumo(uuid)'::regprocedure, 'public.eva_supervisor_corrigir(uuid)'::regprocedure,
    'public.eva_supervisor_ignorar(uuid,text)'::regprocedure, 'public.eva_supervisor_limite_set(uuid,text,numeric)'::regprocedure,
    'public.eva_supervisor_resumo_pendentes(integer)'::regprocedure,
    'public.eva_supervisor_resumo_gravar(uuid,date,text,text,integer,integer)'::regprocedure)),
  'as RPCs do Supervisor são DEFINER com search_path vazio');
select ok(
  has_function_privilege('authenticated','public.eva_supervisor_problemas(uuid,uuid,text,integer)','execute')
  and has_function_privilege('authenticated','public.eva_supervisor_resumo(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_supervisor_corrigir(uuid)','execute')
  and has_function_privilege('authenticated','public.eva_supervisor_ignorar(uuid,text)','execute')
  and has_function_privilege('authenticated','public.eva_supervisor_limite_set(uuid,text,numeric)','execute')
  and not has_function_privilege('anon','public.eva_supervisor_problemas(uuid,uuid,text,integer)','execute')
  and not has_function_privilege('anon','public.eva_supervisor_resumo(uuid)','execute')
  and not has_function_privilege('anon','public.eva_supervisor_corrigir(uuid)','execute')
  and not has_function_privilege('service_role','public.eva_supervisor_corrigir(uuid)','execute')
  and not has_function_privilege('service_role','public.eva_supervisor_problemas(uuid,uuid,text,integer)','execute'),
  'a Diretoria (authenticated) lê e age; anon nunca; service_role não clica');
select ok(
  has_function_privilege('service_role','public.eva_supervisor_tick(integer,timestamptz)','execute')
  and has_function_privilege('service_role','public.eva_supervisor_resumo_pendentes(integer)','execute')
  and has_function_privilege('service_role','public.eva_supervisor_resumo_gravar(uuid,date,text,text,integer,integer)','execute')
  and not has_function_privilege('authenticated','public.eva_supervisor_tick(integer,timestamptz)','execute')
  and not has_function_privilege('authenticated','public.eva_supervisor_resumo_pendentes(integer)','execute')
  and not has_function_privilege('authenticated','public.eva_supervisor_resumo_gravar(uuid,date,text,text,integer,integer)','execute')
  and not has_function_privilege('anon','public.eva_supervisor_tick(integer,timestamptz)','execute'),
  'o tick e o resumo da IA são só do agendador (service_role)');
select ok(not exists(select 1 from pg_proc p join pg_namespace n on n.oid=p.pronamespace
  where n.nspname='private' and p.proname ~ '^eva_supervisor_(apply|find_.*|finders|limite|limite_padrao|reader_assert|registry|run|sync_alert)$'
    and (has_function_privilege('anon',p.oid,'execute') or has_function_privilege('authenticated',p.oid,'execute')
      or has_function_privilege('service_role',p.oid,'execute'))),
  'as funções private do Supervisor não têm EXECUTE para os papéis da API');
select ok((select bool_and(c.relrowsecurity) from pg_class c where c.oid in (
    'private.eva_supervisor_problemas'::regclass,'private.eva_supervisor_runs'::regclass,
    'private.eva_supervisor_limites'::regclass,'private.eva_supervisor_resumos'::regclass))
  and not has_table_privilege('authenticated','private.eva_supervisor_problemas','select')
  and not has_table_privilege('service_role','private.eva_supervisor_problemas','select'),
  'as tabelas do Supervisor têm RLS e nenhum privilégio para os papéis da API');

-- ── Catálogo ──────────────────────────────────────────────────────────────────────────────
select is((select count(*)::integer from private.eva_supervisor_registry()), 11, 'são 11 checagens');
select is((select string_agg(check_key, ',' order by ordem) from private.eva_supervisor_registry()),
  'etapa_status,pagou_sem_lsx,acesso_sem_pagamento,mensagem_indevida,cobranca_indevida,conciliacao,lead_parado,sla_vendedor,sem_responsavel,duplicado,fluxo_erro',
  'as chaves das checagens');
select ok(not exists(select 1 from private.eva_supervisor_registry()
    where coalesce(btrim(titulo),'')='' or coalesce(btrim(regra),'')='' or coalesce(btrim(sugestao),'')=''),
  'toda checagem tem título, regra e sugestão em português');
select is((select string_agg(check_key||':'||correcao_key, ',') from private.eva_supervisor_registry() where autocorrigivel),
  'etapa_status:sync_etapa', 'só a etapa do CRM é corrigível com segurança');
select is((select count(distinct k)::integer from private.eva_supervisor_finders() f, unnest(f.keys) k), 11,
  'cada checagem tem quem a encontre');

-- ── Checagens, uma a uma ──────────────────────────────────────────────────────────────────
select pg_temp.as_service();
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_etapa_status','etapa_status')),
  array[pg_temp.lead(1)], 'etapa x status: só o pagante que ficou em Novo lead');
select is((select (evidence->>'etapa_atual')||'>'||(evidence->>'etapa_correta') from pg_temp.achados('eva_supervisor_find_etapa_status','etapa_status')),
  'NOVO_LEAD>CLIENTE_ATIVO', 'a evidência diz de onde para onde');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_lead_parado','lead_parado')),
  array[pg_temp.lead(4)], 'lead parado: só o que passou do limite sem próxima ação');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_vendedor','sla_vendedor')),
  array[pg_temp.lead(6)], 'prazo do vendedor: só o lead sem ação há 10 horas');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_vendedor','sem_responsavel')),
  array[pg_temp.lead(7)], 'sem responsável: só o lead sem dono há 5 horas');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_duplicado','duplicado')),
  array[pg_temp.lead(9)], 'duplicado: acusa a cópia, não o principal');
select is((select ref_id from pg_temp.achados('eva_supervisor_find_duplicado','duplicado')), pg_temp.lead(8),
  'e aponta o lead principal');
select is((select string_agg(lead_id::text||':'||(evidence->>'motivo'), ',' order by evidence->>'motivo')
             from pg_temp.achados('eva_supervisor_find_mensagem','mensagem_indevida')),
  pg_temp.lead(10)::text||':CANCELADO,'||pg_temp.lead(11)::text||':SAIR',
  'mensagem indevida: o cancelado e quem pediu SAIR');
select is((select count(*)::integer from pg_temp.achados('eva_supervisor_find_conciliacao','cobranca_indevida')), 2,
  'cobrança indevida (conciliação N4): status que não paga e contrato cancelado com cobrança viva');
select is((select array_agg(distinct lead_id) from pg_temp.achados('eva_supervisor_find_conciliacao','cobranca_indevida')),
  array[pg_temp.lead(12)], 'cobrança indevida: do lead 12');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_conciliacao','acesso_sem_pagamento')),
  array[pg_temp.lead(13)], 'acesso sem pagamento: o suspenso com cadastro ativo na LSX');
select is((select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_conciliacao','pagou_sem_lsx')),
  array[pg_temp.lead(14)], 'pagou e sem acesso na LSX: o pagante sem cadastro');
select is((select evidence->>'code' from pg_temp.achados('eva_supervisor_find_conciliacao','conciliacao')),
  'payment_confirmed_installment_open', 'conciliação: pago no Asaas e a parcela continua em aberto');
select is((select evidence->>'problema' from pg_temp.achados('eva_supervisor_find_conciliacao','pagou_sem_lsx')),
  (select label from private.eva_finance_daily_reconciliation_codes() where code='lsx_paying_without_access'),
  'o texto vem da conciliação da N4 (nada foi refeito)');
select is((select count(*)::integer from pg_temp.achados('eva_supervisor_find_fluxo_erro','fluxo_erro')), 0,
  'sem motor de fluxos (ou sem erro), nada a acusar');

-- Relatório fresco da conciliação: o Supervisor reaproveita, não refaz a conta.
insert into private.eva_finance_daily_reconciliations(empresa_id, report_date, summary, items, generated_at) values
  ('b7200000-0000-4000-8000-000000000001', (now() at time zone 'America/Sao_Paulo')::date,
   '{"counts":{"charge_open_excluded_status":1},"divergences":1}',
   jsonb_build_array(jsonb_build_object('code','charge_open_excluded_status','severity','BLOCKING',
     'clientId',pg_temp.lead(2),'installmentId','b7800000-0000-4000-8000-000000000012')), now());
select is((select string_agg(lead_id::text||':'||(evidence->>'code'), ',') from pg_temp.achados('eva_supervisor_find_conciliacao','cobranca_indevida')),
  pg_temp.lead(2)::text||':charge_open_excluded_status', 'relatório da conciliação com menos de 70 minutos é reaproveitado');
update private.eva_finance_daily_reconciliations set generated_at = now() - interval '5 hours'
 where empresa_id = 'b7200000-0000-4000-8000-000000000001';
select is((select count(*)::integer from pg_temp.achados('eva_supervisor_find_conciliacao','cobranca_indevida')), 2,
  'relatório velho não vale: o Supervisor monta de novo');
delete from private.eva_finance_daily_reconciliations where empresa_id = 'b7200000-0000-4000-8000-000000000001';

-- ── Rodada: flag desligada não faz nada ───────────────────────────────────────────────────
select is(jsonb_array_length(public.eva_supervisor_tick(20, now())->'processed'), 0, 'flag desligada: nenhuma empresa é verificada');
select throws_ok($$select public.eva_supervisor_tick(0, now())$$, '22023', null, 'limite inválido é recusado');

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('b7200000-0000-4000-8000-000000000001','eva.supervisor_checagens',true);
create temp table sup_t1 as select public.eva_supervisor_tick(20, now()) as r;
select is((select jsonb_array_length(r->'processed') from sup_t1), 1, 'flag ligada: a empresa é verificada');
select is((select (r->'processed'->0->>'checks')::integer from sup_t1), 11, 'as 11 checagens rodaram');
select is((select (r->'processed'->0->>'opened')::integer from sup_t1), 12, '12 problemas abertos');
select is((select string_agg(check_key||'='||n, ',' order by check_key) from (
    select check_key, count(*) n from private.eva_supervisor_problemas
     where empresa_id='b7200000-0000-4000-8000-000000000001' and status='ABERTO' group by 1) g),
  'acesso_sem_pagamento=1,cobranca_indevida=2,conciliacao=1,duplicado=1,etapa_status=1,lead_parado=1,mensagem_indevida=2,pagou_sem_lsx=1,sem_responsavel=1,sla_vendedor=1',
  'problemas por checagem');
select is((select count(*)::integer from public.eva_data_quality_issues
            where empresa_id='b7200000-0000-4000-8000-000000000001' and entity_type='flow.supervisor' and status='OPEN'),
  10, 'um alerta por checagem em "Precisa de atenção"');
select is((select count(*)::integer from public.eva_data_quality_issues
            where empresa_id='b7200000-0000-4000-8000-000000000002' and entity_type='flow.supervisor'),
  0, 'a outra empresa não recebe nada (nem a flag está ligada para ela)');
select is((select severity from public.eva_data_quality_issues where issue_code='supervisor_mensagem_indevida'
             and empresa_id='b7200000-0000-4000-8000-000000000001'), 'BLOCKING', 'cancelado recebendo mensagem é bloqueante');
select ok(not exists(select 1 from private.eva_supervisor_problemas
    where evidence::text ~ '(Sintético|5541|@)' or problema ~ '(Sintético|5541|@)'),
  'nenhum nome, telefone ou e-mail nas evidências');
select ok(not exists(select 1 from public.eva_data_quality_issues i
    where i.entity_type='flow.supervisor' and i.evidence::text ~ '(Sintético|5541|@)'),
  'nem nos alertas');
select is((select count(*)::integer from public.eva_event_ledger where event_type='supervisor.run'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 1, 'a primeira rodada vai para o livro de eventos');

-- Idempotência.
select is(jsonb_array_length(public.eva_supervisor_tick(20, now() + interval '10 minutes')->'processed'), 0,
  'o tick roda uma vez por hora por empresa');
create temp table sup_t2 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '1 hour') as r;
select is((select (r->>'opened')||'/'||(r->>'changed')||'/'||(r->>'resolved') from sup_t2), '0/0/0',
  'segunda rodada com tudo igual: nada novo, nada mudou, nada resolvido');
select is((select count(*)::integer from public.eva_data_quality_issues
            where empresa_id='b7200000-0000-4000-8000-000000000001' and entity_type='flow.supervisor'), 10,
  'sem alerta repetido');
select is((select count(*)::integer from public.eva_event_ledger where event_type='supervisor.run'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 1, 'sem novidade, sem evento novo');

-- Resolve sozinho: o lead parado volta a ter movimento.
update public.crm_leads set updated_at = now() where id = pg_temp.lead(4);
create temp table sup_t3 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '2 hours') as r;
select is((select (r->>'resolved')::integer from sup_t3), 1, 'o problema que sumiu foi resolvido sozinho');
select is((select status from private.eva_supervisor_problemas where check_key='lead_parado' and lead_id=pg_temp.lead(4)),
  'RESOLVIDO', 'e marcado como resolvido');
select is((select status from public.eva_data_quality_issues where issue_code='supervisor_lead_parado'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 'RESOLVED', 'o alerta da checagem foi fechado');

-- Mudou: uma terceira cópia do mesmo telefone.
set local session_replication_role = replica;
select pg_temp.mk(16, 'EM_CONTATO', '5541988880008', owner => 'EVA');
set local session_replication_role = origin;
create temp table sup_t4 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '3 hours') as r;
select is((select (r->>'opened')||'/'||(r->>'changed') from sup_t4), '1/1', 'cópia nova abre um problema e muda o do lead 9');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='supervisor_duplicado'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 1, 'continua um alerta só');
select is((select (evidence->>'count')::integer from public.eva_data_quality_issues where issue_code='supervisor_duplicado'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 2, 'o alerta foi atualizado com a nova contagem');
select ok((select evidence ? 'changedAt' from public.eva_data_quality_issues where issue_code='supervisor_duplicado'
            and empresa_id='b7200000-0000-4000-8000-000000000001'), 'e registra quando mudou');

-- ── Acesso: Diretoria lê e corrige; quem é de fora, não ───────────────────────────────────
create temp table sup_ids as
select (select id from private.eva_supervisor_problemas where check_key='etapa_status' and lead_id=pg_temp.lead(1) and status='ABERTO') as etapa,
       (select id from private.eva_supervisor_problemas where check_key='duplicado' and lead_id=pg_temp.lead(9) and status='ABERTO') as dup,
       (select id from private.eva_supervisor_problemas where check_key='sla_vendedor' and status='ABERTO') as sla;
grant select on sup_ids to authenticated;

select set_config('request.jwt.claims','{"sub":"b7100000-0000-4000-8000-000000000002","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
select throws_ok($$select public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001')$$, '42501', null, 'de fora não vê os problemas');
select throws_ok($$select public.eva_supervisor_resumo('b7200000-0000-4000-8000-000000000001')$$, '42501', null, 'de fora não vê o resumo');
select throws_ok($$select public.eva_supervisor_corrigir((select etapa from sup_ids))$$, '42501', null, 'de fora não corrige');
select throws_ok($$select public.eva_supervisor_ignorar((select dup from sup_ids), 'quero ignorar')$$, '42501', null, 'de fora não ignora');
select throws_ok($$select public.eva_supervisor_limite_set('b7200000-0000-4000-8000-000000000001','EM_CONTATO',100)$$, '42501', null, 'de fora não mexe nos limites');
reset role;

select set_config('request.jwt.claims','{"sub":"b7100000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
select is((public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001')->>'total')::integer, 12,
  'a Diretoria vê os 12 problemas abertos');
select ok((public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001')->'por_lead')
            ? 'b7500000-0000-4000-8000-000000000009', 'o mapa por lead destaca o lead 9');
select is((public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001', 'b7500000-0000-4000-8000-000000000001')->>'total')::integer, 1,
  'filtrar por lead traz só os problemas dele');
select is(public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001', 'b7500000-0000-4000-8000-000000000001')->'problemas'->0->>'checagem',
  'etapa_status', 'e diz qual checagem');
select ok(public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001', 'b7500000-0000-4000-8000-000000000001')->'problemas'->0->>'regra' <> ''
      and public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001', 'b7500000-0000-4000-8000-000000000001')->'problemas'->0->>'sugestao' <> '',
  'cada problema traz a regra e a sugestão');
select ok((public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000001', 'b7500000-0000-4000-8000-000000000001')->'problemas'->0->>'autocorrigivel')::boolean,
  'e se dá para corrigir com segurança');
select throws_ok($$select public.eva_supervisor_problemas('b7200000-0000-4000-8000-000000000002')$$, '42501', null, 'a Diretoria desta empresa não lê a outra');

-- Um clique: só os casos seguros.
create temp table sup_c1 as select public.eva_supervisor_corrigir((select etapa from sup_ids)) as r;
select ok((select (r->>'ok')::boolean and (r->>'corrigido')::boolean and r->>'etapa_nova'='CLIENTE_ATIVO' from sup_c1),
  'corrigir com 1 clique move o lead para a etapa certa');
select is((public.eva_supervisor_corrigir((select etapa from sup_ids)))->>'motivo', 'ja_tratado', 'clicar de novo não faz nada');
select is((public.eva_supervisor_corrigir((select dup from sup_ids)))->>'motivo', 'sem_correcao_segura',
  'o que não é seguro não tem clique: devolve a sugestão');
select throws_ok($$select public.eva_supervisor_corrigir('00000000-0000-4000-8000-000000000000')$$, '22023', null, 'problema que não existe');
reset role;
select is(pg_temp.etapa(1), 'CLIENTE_ATIVO', 'o lead 1 foi movido de verdade');
select is((select status||':'||corrected_mode from private.eva_supervisor_problemas where id=(select etapa from sup_ids)),
  'CORRIGIDO:MANUAL', 'o problema ficou corrigido (manual)');
select ok(exists(select 1 from public.eva_event_ledger where event_type='supervisor.problem.corrected'
    and aggregate_id=(select etapa from sup_ids) and reason_code='CLEVEL_DECISION' and actor_user_id='b7100000-0000-4000-8000-000000000001'),
  'a correção fica no livro de eventos, com quem clicou');
select is((select count(*)::integer from public.eva_data_quality_issues where issue_code='supervisor_etapa_status'
            and empresa_id='b7200000-0000-4000-8000-000000000001' and status='OPEN'), 0, 'o alerta da etapa foi fechado');

-- Ignorar (com motivo) e limites.
select set_config('request.jwt.claims','{"sub":"b7100000-0000-4000-8000-000000000001","role":"authenticated"}',true);
set local role authenticated;
select throws_ok($$select public.eva_supervisor_ignorar((select dup from sup_ids), 'x')$$, '22023', null, 'ignorar exige motivo');
select ok((public.eva_supervisor_ignorar((select dup from sup_ids), 'É a mesma pessoa em dois chips, já combinado'))->>'ok' = 'true', 'a Diretoria ignora com motivo');
select throws_ok($$select public.eva_supervisor_limite_set('b7200000-0000-4000-8000-000000000001','NADA',10)$$, '22023', null, 'limite desconhecido');
select throws_ok($$select public.eva_supervisor_limite_set('b7200000-0000-4000-8000-000000000001','EM_CONTATO',0)$$, '22023', null, 'prazo inválido');
select ok((public.eva_supervisor_limite_set('b7200000-0000-4000-8000-000000000001','SLA_VENDEDOR',24))->>'ok' = 'true', 'a Diretoria ajusta o prazo do vendedor');
reset role;
select is(private.eva_supervisor_limite('b7200000-0000-4000-8000-000000000001','SLA_VENDEDOR'), 24::numeric, 'o limite novo vale');
select is(private.eva_supervisor_limite('b7200000-0000-4000-8000-000000000001','EM_CONTATO'), 72::numeric, 'sem ajuste, vale o padrão');
select pg_temp.as_service();
select is((select count(*)::integer from pg_temp.achados('eva_supervisor_find_vendedor','sla_vendedor')), 0,
  'com prazo de 24 horas, o vendedor que levou 10 está dentro');
create temp table sup_t5 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '4 hours') as r;
select is((select status from private.eva_supervisor_problemas where id=(select dup from sup_ids)), 'IGNORADO',
  'o problema ignorado não reabre');
select is((select count(*)::integer from private.eva_supervisor_problemas where check_key='sla_vendedor' and status='ABERTO'), 0,
  'o prazo maior resolveu o do vendedor');
select is((select (evidence->>'count')::integer from public.eva_data_quality_issues where issue_code='supervisor_duplicado'
            and empresa_id='b7200000-0000-4000-8000-000000000001' and status='OPEN'), 1,
  'o alerta de duplicado conta só o que sobrou (a cópia nova)');

-- ── Auto-correção, atrás da flag ──────────────────────────────────────────────────────────
set local session_replication_role = replica;
select pg_temp.mk(17, 'NOVO_LEAD', '5541900000017');
set local session_replication_role = origin;
select pg_temp.st(17, 'PAGANTE');
create temp table sup_t6 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '5 hours') as r;
select is((select (r->>'autocorrected')::integer from sup_t6), 0, 'flag de auto-correção desligada: não corrige sozinho');
select is(pg_temp.etapa(17), 'NOVO_LEAD', 'o lead 17 continua na etapa errada');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('b7200000-0000-4000-8000-000000000001','eva.supervisor_autocorrecao',true);
create temp table sup_t7 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '6 hours') as r;
select is((select (r->>'autocorrected')::integer from sup_t7), 1, 'flag ligada: corrige sozinho o caso seguro');
select is(pg_temp.etapa(17), 'CLIENTE_ATIVO', 'o lead 17 foi para a etapa certa');
select is((select status||':'||corrected_mode from private.eva_supervisor_problemas where check_key='etapa_status' and lead_id=pg_temp.lead(17)),
  'CORRIGIDO:AUTO', 'registrado como correção automática');
select ok(exists(select 1 from public.eva_event_ledger where event_type='supervisor.problem.corrected'
    and reason_code='SYSTEM_RECONCILIATION' and payload->>'mode'='AUTO'), 'e vai para o livro de eventos');
select is((select count(*)::integer from private.eva_supervisor_problemas where check_key='cobranca_indevida' and status='ABERTO'), 2,
  'a auto-correção não encosta no que não é seguro (cobrança)');

-- ── A conciliação diária já avisa: o Supervisor não duplica o alerta ──────────────────────
select is((select count(*)::integer from public.eva_data_quality_issues where entity_type='flow.supervisor'
            and issue_code in ('supervisor_conciliacao','supervisor_cobranca_indevida','supervisor_pagou_sem_lsx','supervisor_acesso_sem_pagamento')
            and status='OPEN'), 4, 'sem a conciliação diária ligada, o Supervisor avisa as 4 checagens de dinheiro e LSX');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('b7200000-0000-4000-8000-000000000001','eva.finance_daily_reconciliation',true);
create temp table sup_t8 as select private.eva_supervisor_run('b7200000-0000-4000-8000-000000000001', now() + interval '7 hours') as r;
select is((select count(*)::integer from public.eva_data_quality_issues where entity_type='flow.supervisor'
            and issue_code in ('supervisor_conciliacao','supervisor_cobranca_indevida','supervisor_pagou_sem_lsx','supervisor_acesso_sem_pagamento')
            and status='OPEN'), 0, 'com a conciliação diária ligada, o alerta fica só com ela');
select is((select count(*)::integer from private.eva_supervisor_problemas where status='ABERTO'
            and check_key in ('conciliacao','cobranca_indevida','pagou_sem_lsx','acesso_sem_pagamento')), 5,
  'mas os problemas continuam no Flow, com o lead destacado');

-- ── Resumo do card Supervisor (aba Agentes) ───────────────────────────────────────────────
select set_config('request.jwt.claims','{"sub":"b7100000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
set local role authenticated;
create temp table sup_r1 as select public.eva_supervisor_resumo('b7200000-0000-4000-8000-000000000001') as r;
reset role;
select ok((select (r->>'ligado')::boolean and (r->>'autocorrecao')::boolean from sup_r1), 'o card mostra ligado e auto-correção ligada');
select ok((select (r->>'checagens_hoje')::integer >= 11 from sup_r1), 'checagens de hoje');
select is((select (r->>'problemas_abertos')::integer from sup_r1),
  (select count(*)::integer from private.eva_supervisor_problemas where empresa_id='b7200000-0000-4000-8000-000000000001' and status='ABERTO'),
  'problemas abertos batem com a tabela');
select is((select (r->>'corrigidos')::integer||'/'||(r->>'corrigidos_automaticos') from sup_r1), '2/1', 'corrigidos hoje: 2, 1 deles automático');
select is((select jsonb_array_length(r->'por_checagem') from sup_r1), 11, 'o card lista as 11 checagens');
select ok((select r->'limites' ? 'SLA_VENDEDOR' from sup_r1), 'e os limites vigentes');

-- ── Resumo diário com IA ──────────────────────────────────────────────────────────────────
select pg_temp.as_service();
select is(jsonb_array_length(public.eva_supervisor_resumo_pendentes(5)), 0, 'flag do resumo desligada: nada a resumir');
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('b7200000-0000-4000-8000-000000000001','eva.supervisor_resumo_ia',true);
create temp table sup_p1 as select public.eva_supervisor_resumo_pendentes(5) as r;
select is((select jsonb_array_length(r) from sup_p1), 1, 'flag ligada: uma empresa pede resumo');
select ok(not (select r::text ~ '(Sintético|5541|@)' from sup_p1), 'a entrada da IA não leva dado pessoal');
select ok((select r->0 ? 'por_checagem' and r->0 ? 'problemas_abertos' from sup_p1), 'só números e títulos');
select ok((public.eva_supervisor_resumo_gravar('b7200000-0000-4000-8000-000000000001',
  (now() at time zone 'America/Sao_Paulo')::date, 'Hoje o Supervisor achou 10 pontos.', 'gpt-4o-mini', 120, 40))->>'ok' = 'true', 'o resumo é gravado');
select is(jsonb_array_length(public.eva_supervisor_resumo_pendentes(5)), 0, 'um resumo por empresa e dia');
select throws_ok($$select public.eva_supervisor_resumo_gravar('b7200000-0000-4000-8000-000000000001', current_date, '', 'gpt-4o-mini')$$,
  '22023', null, 'texto vazio é recusado');
select set_config('request.jwt.claims','{"sub":"b7100000-0000-4000-8000-000000000001","role":"authenticated"}',true);
select set_config('request.jwt.claim.role','authenticated',true);
select throws_ok($$select public.eva_supervisor_resumo_gravar('b7200000-0000-4000-8000-000000000001', current_date, 'x', 'gpt-4o-mini')$$,
  '42501', null, 'só o agendador grava o resumo');
set local role authenticated;
select is(public.eva_supervisor_resumo('b7200000-0000-4000-8000-000000000001')->>'resumo_ia', 'Hoje o Supervisor achou 10 pontos.',
  'o card mostra o resumo do dia');
reset role;

-- ── Fluxo publicado com erro (só com o motor de fluxos) ───────────────────────────────────
create temp table sup_fluxo as select to_regclass('public.eva_flow_runs') is null as criada;
do $$ begin
  if to_regclass('public.eva_flow_runs') is null and to_regclass('public.eva_flows') is null then
    create table public.eva_flows(id uuid primary key, empresa_id uuid not null, status text not null);
    create table public.eva_flow_runs(id uuid primary key, flow_id uuid not null, lead_id uuid, status text not null,
      updated_at timestamptz not null default now());
    insert into public.eva_flows values
      ('b7b00000-0000-4000-8000-000000000001','b7200000-0000-4000-8000-000000000001','PUBLICADO'),
      ('b7b00000-0000-4000-8000-000000000002','b7200000-0000-4000-8000-000000000001','PAUSADO');
    insert into public.eva_flow_runs values
      ('b7c00000-0000-4000-8000-000000000001','b7b00000-0000-4000-8000-000000000001','b7500000-0000-4000-8000-000000000002','ERRO',now()),
      ('b7c00000-0000-4000-8000-000000000002','b7b00000-0000-4000-8000-000000000002','b7500000-0000-4000-8000-000000000003','ERRO',now()),
      ('b7c00000-0000-4000-8000-000000000003','b7b00000-0000-4000-8000-000000000001','b7500000-0000-4000-8000-000000000003','CONCLUIDO',now()),
      ('b7c00000-0000-4000-8000-000000000004','b7b00000-0000-4000-8000-000000000001','b7500000-0000-4000-8000-000000000005','ERRO',now() - interval '3 days');
  end if;
end $$;
select pg_temp.as_service();
select ok(not (select criada from sup_fluxo)
  or (select array_agg(lead_id) from pg_temp.achados('eva_supervisor_find_fluxo_erro','fluxo_erro')) = array[pg_temp.lead(2)],
  'fluxo publicado com erro nas últimas 24 horas: só o run com erro do fluxo publicado');

select * from finish();
rollback;
