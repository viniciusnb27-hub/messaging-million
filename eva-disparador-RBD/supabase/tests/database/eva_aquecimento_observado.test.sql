begin;

create extension if not exists pgtap with schema extensions;

select plan(51);

-- Estrutura, RLS e grants ---------------------------------------------------------------------
select has_table('private', 'eva_warmup_observed_messages', 'o aquecimento observado tem tabela própria');
select has_table('private', 'eva_warmup_partner_numbers', 'os números parceiros têm tabela própria');
select ok(
  (select relrowsecurity from pg_class where oid = 'private.eva_warmup_observed_messages'::regclass)
  and (select relrowsecurity from pg_class where oid = 'private.eva_warmup_partner_numbers'::regclass),
  'RLS ligada nas duas tabelas novas'
);
select ok(
  exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_warmup_observed_messages')
  and exists (select 1 from pg_policies where schemaname = 'private' and tablename = 'eva_warmup_partner_numbers'),
  'as duas tabelas novas têm policy explícita'
);
select ok(
  not has_table_privilege('authenticated', 'private.eva_warmup_observed_messages', 'SELECT')
  and not has_table_privilege('anon', 'private.eva_warmup_observed_messages', 'SELECT'),
  'o navegador não lê o aquecimento direto da tabela'
);
select ok(
  has_function_privilege('service_role', 'public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_warmup_review_hold(uuid,uuid,uuid)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_warmup_review_hold(uuid,uuid,uuid)', 'EXECUTE'),
  'só o servidor decide a entrada e segura a IA'
);
select ok(
  has_function_privilege('authenticated', 'public.eva_warmup_observed_overview(uuid)', 'EXECUTE')
  and not has_function_privilege('service_role', 'public.eva_warmup_observed_overview(uuid)', 'EXECUTE'),
  'a tela é só do usuário logado'
);
select ok(
  has_function_privilege('service_role', 'public.eva_automind_cycle_plan(integer,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_automind_cycle_plan(integer,integer)', 'EXECUTE')
  and has_function_privilege('service_role', 'public.eva_automind_cycle_enroll_begin(uuid,uuid,uuid,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_automind_cycle_enroll_begin(uuid,uuid,uuid,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'public.eva_warmup_review_claim(integer)', 'EXECUTE'),
  'o ciclo automático e a fila do LLM são só do servidor'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('eva_warmup_inbound_decide', 'eva_warmup_review_hold', 'eva_warmup_review_claim',
                        'eva_warmup_review_suggest', 'eva_warmup_observed_purge', 'eva_warmup_observed_overview',
                        'eva_warmup_observed_thread', 'eva_warmup_review_resolve', 'eva_warmup_partner_set',
                        'eva_automind_cycle_plan', 'eva_automind_cycle_enroll_begin', 'eva_automind_remove_begin')
      and has_function_privilege('anon', p.oid, 'EXECUTE')),
  0, 'nenhuma função nova ou redefinida tem EXECUTE para anon'
);
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public'
      and p.proname in ('eva_warmup_inbound_decide', 'eva_warmup_review_hold', 'eva_warmup_review_claim',
                        'eva_warmup_review_suggest', 'eva_warmup_observed_purge', 'eva_warmup_observed_overview',
                        'eva_warmup_observed_thread', 'eva_warmup_review_resolve', 'eva_warmup_partner_set',
                        'eva_automind_cycle_plan', 'eva_automind_cycle_enroll_begin', 'eva_automind_remove_begin')
      and p.prosecdef and coalesce(p.proconfig, '{}') @> array['search_path=""']),
  12, 'as 12 funções novas ou redefinidas são SECURITY DEFINER com search_path vazio'
);
select is(
  (select count(*)::integer from private.eva_feature_flag_defaults
    where flag_key in ('eva.aquecimento_observado', 'eva.aquecimento_revisar_llm', 'eva.aquecimento_ciclo')
      and not enabled),
  3, 'as três flags novas nascem desligadas'
);
select ok(
  position('crm_leads' in pg_get_functiondef('public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)'::regprocedure)) > 0
  and position('public.conversations' in pg_get_functiondef('public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)'::regprocedure)) > 0
  and position('crm_campaign_snapshot_recipients' in pg_get_functiondef('public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)'::regprocedure)) > 0,
  'contato conhecido (conversa, lead ou campanha) é sempre cliente'
);
select ok(
  position('learned' in pg_get_functiondef('public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)'::regprocedure)) = 0
  and position('eva_warmup_partner_numbers(' in pg_get_functiondef('public.eva_warmup_inbound_decide(uuid,text,text,text,text,text)'::regprocedure)) = 0,
  'a entrada nunca aprende número parceiro sozinha'
);
select ok(private.eva_warmup_phone_key('+55 (11) 97777-0001') = '551177770001'
  and private.eva_warmup_phone_key('551177770001') = '551177770001'
  and private.eva_warmup_phone_key('5511955550001') = '5511955550001',
  'o celular com e sem o 9 vira a mesma chave; fora da faixa de celular o número fica igual');

-- Fixtures -----------------------------------------------------------------------------------
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a8000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'aquecimento-owner@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
), (
  'a8000000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'aquecimento-outro@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
) on conflict (id) do nothing;

insert into public.crm_empresas (id, name, slug, active) values
  ('a8000000-0000-4000-8000-000000000010', 'Aquecimento Test', 'aquecimento-test', true),
  ('a8000000-0000-4000-8000-000000000011', 'Outra Empresa', 'aquecimento-outra', true);
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number) values
  ('a8000000-0000-4000-8000-000000000030', 'a8000000-0000-4000-8000-000000000001',
   'Chip A', 'aq-chip-a', 'connected', 'uazapi', '5541999980001'),
  ('a8000000-0000-4000-8000-000000000031', 'a8000000-0000-4000-8000-000000000001',
   'Chip B', 'aq-chip-b', 'connected', 'uazapi', '5541999980002'),
  ('a8000000-0000-4000-8000-000000000032', 'a8000000-0000-4000-8000-000000000001',
   'Chip de outra empresa', 'aq-chip-x', 'connected', 'uazapi', '5541999980003');
insert into public.device_empresa_assignments (device_id, empresa_id) values
  ('a8000000-0000-4000-8000-000000000030', 'a8000000-0000-4000-8000-000000000010'),
  ('a8000000-0000-4000-8000-000000000031', 'a8000000-0000-4000-8000-000000000010'),
  ('a8000000-0000-4000-8000-000000000032', 'a8000000-0000-4000-8000-000000000011');
insert into private.eva_warmup_pool_members (empresa_id, device_id, persona_name, reason, enrolled_by) values
  ('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000030', 'Ana', 'pgTAP', 'a8000000-0000-4000-8000-000000000001'),
  ('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000031', 'Bia', 'pgTAP', 'a8000000-0000-4000-8000-000000000001');
insert into private.eva_automind_enrollments (
  empresa_id, device_id, instance_name, status, last_operation, attempt_key, enrolled_at, created_by
) values
  ('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000030', 'aq-chip-a', 'enrolled', 'enroll',
   'a8000000-0000-4000-8000-000000000040', now() - interval '2 days', 'a8000000-0000-4000-8000-000000000001'),
  ('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000031', 'aq-chip-b', 'enrolled', 'enroll',
   'a8000000-0000-4000-8000-000000000041', now() - interval '2 days', 'a8000000-0000-4000-8000-000000000001');
-- Produção exige o dono do agente como membro ativo da empresa (trigger crm_assign_agent_company).
insert into public.profiles (id, name, active)
values ('a8000000-0000-4000-8000-000000000001', 'Dono pgTAP', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
values ('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000001', 'operator', true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents (id, user_id, empresa_id, name, type, status)
values ('a8000000-0000-4000-8000-000000000060', 'a8000000-0000-4000-8000-000000000001',
        'a8000000-0000-4000-8000-000000000010', 'Agente pgTAP', 'receptive', 'active');
insert into public.conversations (id, agent_id, device_id, contact_number, empresa_id)
values ('a8000000-0000-4000-8000-000000000070', 'a8000000-0000-4000-8000-000000000060',
        'a8000000-0000-4000-8000-000000000030', '5511955550001', 'a8000000-0000-4000-8000-000000000010');
insert into public.conversations (id, agent_id, device_id, contact_number, empresa_id)
values ('a8000000-0000-4000-8000-000000000071', 'a8000000-0000-4000-8000-000000000060',
        'a8000000-0000-4000-8000-000000000030', '5511933330001', 'a8000000-0000-4000-8000-000000000010');

-- Flag desligada: comportamento de antes ---------------------------------------------------------
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511966660001', 'in', 'oi', 'x-0', null)->>'reason',
  'legacy', 'flag desligada mantém a regra antiga'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511966660001', 'out', 'oi', 'x-1', null)->>'decision',
  'ignored', 'flag desligada não grava a saída'
);
reset role;
select is((select count(*)::integer from private.eva_warmup_observed_messages
            where empresa_id = 'a8000000-0000-4000-8000-000000000010'), 0,
  'flag desligada não grava nada');

insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('a8000000-0000-4000-8000-000000000010', 'eva.aquecimento_observado', true);
insert into private.eva_warmup_partner_numbers (empresa_id, partner_key, kind, source, reason) values
  ('a8000000-0000-4000-8000-000000000010', private.eva_warmup_phone_key('5541988880001'), 'customer', 'manual', 'pgTAP'),
  ('a8000000-0000-4000-8000-000000000010', private.eva_warmup_phone_key('5511972220001'), 'partner', 'automind', 'pgTAP');

-- Flag ligada ----------------------------------------------------------------------------------
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5541988880001', 'in', 'quero o plano', 'c-1', null)->>'decision',
  'customer', 'número marcado como cliente segue o funil'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511972220001', 'in', 'bom dia', 'p-1', null)->>'reason',
  'partner_list', 'número da lista do Automind é aquecimento'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '551172220001', 'out', 'tudo bem?', 'p-2', null)->>'reason',
  'partner_list', 'parceiro com ou sem o 9 é o mesmo número'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000031', '5541999980001', 'in', 'oi', 'i-3', null)->>'reason',
  'own_chip', 'outro chip da mesma empresa é aquecimento'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000031', '5541999980003', 'in', 'oi', 'i-4', 'robot')->>'decision',
  'review', 'chip de outra empresa não é aquecimento: vai para revisar'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511977770001', 'out', 'bom dia', 'o-1', null)->>'reason',
  'outbound_unconfirmed', 'saída para número fora do CRM só é observada'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000031', '5511977770001', 'out', 'oi', 'o-2', null)->>'decision',
  'warmup', 'saída em dois chips continua só observação'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511977770001', 'in', 'oi', 'i-5', 'robot')->>'decision',
  'review', 'resposta de quem só apareceu na saída vai para revisar (nada aprendido pela saída)'
);
reset role;
select is((select count(*)::integer from private.eva_warmup_partner_numbers
            where empresa_id = 'a8000000-0000-4000-8000-000000000010'), 2,
  'nenhum número parceiro foi aprendido sozinho');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- Revisar: segue o funil, a IA espera ----------------------------------------------------------
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511955550001', 'in', 'oi', 'n-1', 'robot')->>'decision',
  'customer', 'quem já tem conversa é cliente mesmo escrevendo "oi"'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511933330009', 'in', 'oi', 'n-2', 'robot')->>'decision',
  'review', 'número novo escrevendo "oi" vai para revisar'
);
select is(
  public.eva_warmup_inbound_decide('a8000000-0000-4000-8000-000000000030', '5511933330009', 'in', 'oi', 'n-2', 'robot')->>'reason',
  'duplicate', 'reentrega do webhook não grava de novo'
);
select is(
  public.eva_warmup_review_hold(
    (select id from private.eva_warmup_observed_messages where external_id = 'n-2'),
    'a8000000-0000-4000-8000-000000000071', null)->>'held',
  'true', 'o item de revisar segura a IA da conversa'
);
reset role;
select ok((select agent_paused and paused_by = 'human' from public.conversations
            where id = 'a8000000-0000-4000-8000-000000000071'),
  'a conversa fica pausada por humano, no funil');
select ok((select review_due_at between now() + interval '119 minutes' and now() + interval '121 minutes'
             and suggestion = 'robot' and suggestion_source = 'rule'
             from private.eva_warmup_observed_messages where external_id = 'n-2'),
  'o item tem prazo de 2 h e a sugestão da regra');

-- Prazo vencido: vale cliente, a IA volta.
update private.eva_warmup_observed_messages set review_due_at = now() - interval '1 minute' where external_id = 'n-2';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_warmup_observed_purge(15), 0, 'a retenção não apaga nada recente');
reset role;
select is((select review_status from private.eva_warmup_observed_messages where external_id = 'n-2'), 'customer',
  'prazo vencido resolve como cliente');
select ok((select not agent_paused and paused_by = 'none' from public.conversations
            where id = 'a8000000-0000-4000-8000-000000000071'),
  'prazo vencido devolve a conversa à IA');
select ok((select text_content is null from private.eva_warmup_observed_messages where external_id = 'n-2'),
  'resolvido como cliente, o texto sai da tabela do aquecimento');

-- Fila do LLM: só com a flag.
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_warmup_review_claim(20), '[]'::jsonb, 'sem a flag do LLM a fila fica vazia');
reset role;
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('a8000000-0000-4000-8000-000000000010', 'eva.aquecimento_revisar_llm', true);
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select ok(jsonb_array_length(public.eva_warmup_review_claim(20)) >= 1, 'com a flag a fila entrega os pendentes');
select is(
  public.eva_warmup_review_suggest((select id from private.eva_warmup_observed_messages where external_id = 'i-5'), 'human')->>'ok',
  'true', 'o LLM só grava a sugestão'
);
reset role;
select is((select review_status from private.eva_warmup_observed_messages where external_id = 'i-5'), 'pending',
  'sugestão do LLM não resolve o item');

select ok(
  not exists (select 1 from private.eva_warmup_observed_messages
               where classification = 'customer' and text_content is not null),
  'o alerta de cliente não guarda o texto'
);
update private.eva_warmup_observed_messages set observed_at = now() - interval '16 days' where external_id = 'p-1';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(public.eva_warmup_observed_purge(15), 1, 'a retenção apaga o que passou de 15 dias');

-- Ciclo ------------------------------------------------------------------------------------------
select is(public.eva_automind_cycle_plan(6, 20), '{"remove":[],"enroll":[]}'::jsonb,
  'ciclo desligado não planeja nada');
select is(
  public.eva_automind_cycle_enroll_begin('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000031',
    'a8000000-0000-4000-8000-000000000050', 6)->>'allowed',
  'false', 'ciclo desligado não reinscreve'
);
select is(
  public.eva_automind_remove_begin('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000031',
    'a8000000-0000-4000-8000-000000000051', 'dispatch')->>'allowed',
  'true', 'o servidor tira do Automind o chip que entrou em disparo'
);
do $$ begin
  perform public.eva_automind_finish('a8000000-0000-4000-8000-000000000031', 'a8000000-0000-4000-8000-000000000051', 'removed', null);
end $$;
reset role;
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('a8000000-0000-4000-8000-000000000010', 'eva.aquecimento_ciclo', true);
update private.eva_automind_enrollments set removed_at = now() - interval '7 hours', updated_at = now() - interval '7 hours'
 where device_id = 'a8000000-0000-4000-8000-000000000031';
select ok(
  not private.eva_automind_chip_busy('a8000000-0000-4000-8000-000000000031', 6)
  and (select status = 'removed' and last_trigger = 'dispatch' from private.eva_automind_enrollments
        where device_id = 'a8000000-0000-4000-8000-000000000031'),
  'chip tirado por disparo e ocioso, sem rotação, campanha ou conversa ao vivo, está livre'
);
insert into public.conversations (agent_id, device_id, contact_number, empresa_id, last_message_at)
values ('a8000000-0000-4000-8000-000000000060', 'a8000000-0000-4000-8000-000000000031', '5511911110001',
        'a8000000-0000-4000-8000-000000000010', now() - interval '1 hour');
select ok(
  private.eva_automind_chip_busy('a8000000-0000-4000-8000-000000000031', 6)
  and not private.eva_automind_cycle_idle('a8000000-0000-4000-8000-000000000010', 'a8000000-0000-4000-8000-000000000031', 6),
  'conversa ao vivo no chip impede a volta ao aquecimento'
);
select ok(
  position('agent_devices' in pg_get_functiondef('private.eva_automind_chip_busy(uuid,integer)'::regprocedure)) > 0
  and position('blast_campaigns' in pg_get_functiondef('private.eva_automind_chip_busy(uuid,integer)'::regprocedure)) > 0,
  'rotação de vendas e campanha agendada também impedem a volta'
);

-- Tela: permissões e texto ---------------------------------------------------------------------
select set_config('request.jwt.claims',
  '{"sub":"a8000000-0000-4000-8000-000000000002","role":"authenticated"}', true);
select throws_ok(
  $$ select public.eva_warmup_observed_overview('a8000000-0000-4000-8000-000000000010') $$,
  '42501', null, 'quem não tem integrations.read não vê o aquecimento'
);
select throws_ok(
  $$ select public.eva_warmup_review_resolve('a8000000-0000-4000-8000-000000000010',
       (select null::uuid), 'customer', 'teste') $$,
  '42501', null, 'só o dono resolve um caso de revisar'
);
select ok(
  position('case when v_owner then t.text_content end' in pg_get_functiondef('public.eva_warmup_observed_thread(uuid,uuid,text)'::regprocedure)) > 0
  and position('case when v_owner then r.text_content end' in pg_get_functiondef('public.eva_warmup_observed_overview(uuid)'::regprocedure)) > 0
  and position('case when v_owner then c.last_text end' in pg_get_functiondef('public.eva_warmup_observed_overview(uuid)'::regprocedure)) > 0,
  'quem só tem integrations.read recebe o texto como null'
);

select * from finish();
rollback;
