begin;

create extension if not exists pgtap with schema extensions;

select plan(14);

select has_column('private', 'eva_warmup_observed_messages', 'hold_paused_at',
  'o hold tem marca própria de pausa');
select is(
  (select count(*)::integer from pg_proc p join pg_namespace n on n.oid = p.pronamespace
    where n.nspname = 'public' and p.proname in ('eva_warmup_inbound_decide', 'eva_warmup_review_hold')
      and p.prosecdef and coalesce(p.proconfig, '{}') @> array['search_path=""']
      and not has_function_privilege('anon', p.oid, 'EXECUTE')
      and not has_function_privilege('authenticated', p.oid, 'EXECUTE')
      and has_function_privilege('service_role', p.oid, 'EXECUTE')),
  2, 'decide e hold seguem DEFINER, search_path vazio e só do service_role'
);

-- Fixtures -----------------------------------------------------------------------------------
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values (
  'a9000000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'aquecimento-ajustes@example.test', 'not-used-in-tests',
  now(), '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()
) on conflict (id) do nothing;
insert into public.profiles (id, name, active)
values ('a9000000-0000-4000-8000-000000000001', 'Dono pgTAP', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas (id, name, slug, active)
values ('a9000000-0000-4000-8000-000000000010', 'Aquecimento Ajustes', 'aquecimento-ajustes', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active)
values ('a9000000-0000-4000-8000-000000000010', 'a9000000-0000-4000-8000-000000000001', 'operator', true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.devices (id, user_id, name, instance_name, status, provider, phone_number) values
  ('a9000000-0000-4000-8000-000000000030', 'a9000000-0000-4000-8000-000000000001',
   'Chip A', 'aj-chip-a', 'connected', 'uazapi', '5541999970001'),
  ('a9000000-0000-4000-8000-000000000031', 'a9000000-0000-4000-8000-000000000001',
   'Chip B', 'aj-chip-b', 'connected', 'uazapi', '5541999970002');
insert into public.device_empresa_assignments (device_id, empresa_id) values
  ('a9000000-0000-4000-8000-000000000030', 'a9000000-0000-4000-8000-000000000010'),
  ('a9000000-0000-4000-8000-000000000031', 'a9000000-0000-4000-8000-000000000010');
insert into private.eva_warmup_pool_members (empresa_id, device_id, persona_name, reason, enrolled_by)
values ('a9000000-0000-4000-8000-000000000010', 'a9000000-0000-4000-8000-000000000030', 'Ana', 'pgTAP',
        'a9000000-0000-4000-8000-000000000001');
insert into private.eva_automind_enrollments (
  empresa_id, device_id, instance_name, status, last_operation, attempt_key, enrolled_at, created_by
) values ('a9000000-0000-4000-8000-000000000010', 'a9000000-0000-4000-8000-000000000030', 'aj-chip-a', 'enrolled',
          'enroll', 'a9000000-0000-4000-8000-000000000040', now() - interval '2 days',
          'a9000000-0000-4000-8000-000000000001');
insert into public.agents (id, user_id, empresa_id, name, type, status)
values ('a9000000-0000-4000-8000-000000000060', 'a9000000-0000-4000-8000-000000000001',
        'a9000000-0000-4000-8000-000000000010', 'Agente pgTAP', 'receptive', 'active');
-- 071: conversa que a revisão fechou como aquecimento. 072: nova (hold pausa). 073: pausada à mão.
-- 074: conversa com o número de outro chip nosso.
insert into public.conversations (id, agent_id, device_id, contact_number, empresa_id, status, agent_paused, paused_by) values
  ('a9000000-0000-4000-8000-000000000071', 'a9000000-0000-4000-8000-000000000060',
   'a9000000-0000-4000-8000-000000000030', '5511977710001', 'a9000000-0000-4000-8000-000000000010', 'closed', true, 'human'),
  ('a9000000-0000-4000-8000-000000000072', 'a9000000-0000-4000-8000-000000000060',
   'a9000000-0000-4000-8000-000000000030', '5511977720001', 'a9000000-0000-4000-8000-000000000010', 'active', false, 'none'),
  ('a9000000-0000-4000-8000-000000000073', 'a9000000-0000-4000-8000-000000000060',
   'a9000000-0000-4000-8000-000000000030', '5511977730001', 'a9000000-0000-4000-8000-000000000010', 'active', true, 'human'),
  ('a9000000-0000-4000-8000-000000000074', 'a9000000-0000-4000-8000-000000000060',
   'a9000000-0000-4000-8000-000000000030', '5541999970002', 'a9000000-0000-4000-8000-000000000010', 'active', false, 'none');
insert into private.eva_feature_flag_overrides (empresa_id, flag_key, enabled)
values ('a9000000-0000-4000-8000-000000000010', 'eva.aquecimento_observado', true);
insert into private.eva_warmup_partner_numbers (empresa_id, partner_key, kind, source, reason)
values ('a9000000-0000-4000-8000-000000000010', private.eva_warmup_phone_key('5511977710001'), 'partner', 'review',
        'é aquecimento');

set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- 1. Depois de "é aquecimento", o parceiro não volta como cliente.
select is(
  public.eva_warmup_inbound_decide('a9000000-0000-4000-8000-000000000030', '5511977710001', 'in', 'bom dia', 'a-1', null)->>'reason',
  'partner_list', 'parceiro marcado na revisão continua aquecimento, mesmo com a conversa fechada'
);
reset role;
select ok((select status = 'closed' and agent_paused from public.conversations
            where id = 'a9000000-0000-4000-8000-000000000071'),
  'a conversa fechada pela revisão não reabre');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  public.eva_warmup_inbound_decide('a9000000-0000-4000-8000-000000000030', '5541999970002', 'in', 'oi', 'a-2', null)->>'reason',
  'own_chip', 'outro chip da empresa é aquecimento mesmo com conversa antiga'
);
reset role;
update private.eva_warmup_partner_numbers set kind = 'customer'
 where empresa_id = 'a9000000-0000-4000-8000-000000000010' and partner_key = private.eva_warmup_phone_key('5511977710001');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select is(
  public.eva_warmup_inbound_decide('a9000000-0000-4000-8000-000000000030', '5511977710001', 'in', 'quero o plano', 'a-3', null)->>'decision',
  'customer', 'cliente marcado pelo dono continua vencendo'
);

-- 2. O hold só desfaz a pausa que ele mesmo fez.
select is(
  public.eva_warmup_inbound_decide('a9000000-0000-4000-8000-000000000030', '5511966620001', 'in', 'oi', 'h-1', 'robot')->>'decision',
  'review', 'número novo vai para revisar');
select is(
  public.eva_warmup_review_hold((select id from private.eva_warmup_observed_messages where external_id = 'h-1'),
    'a9000000-0000-4000-8000-000000000072', null)->>'held',
  'true', 'o hold segura a conversa nova');
select is(
  public.eva_warmup_inbound_decide('a9000000-0000-4000-8000-000000000030', '5511966630001', 'in', 'oi', 'h-2', 'robot')->>'decision',
  'review', 'outro número novo vai para revisar');
select is(
  public.eva_warmup_review_hold((select id from private.eva_warmup_observed_messages where external_id = 'h-2'),
    'a9000000-0000-4000-8000-000000000073', null)->>'held',
  'true', 'o hold liga o item à conversa já pausada à mão');
reset role;
select ok(
  (select hold_paused_at is not null from private.eva_warmup_observed_messages where external_id = 'h-1')
  and (select hold_paused_at is null from private.eva_warmup_observed_messages where external_id = 'h-2'),
  'só a pausa feita pelo hold leva a marca'
);

update private.eva_warmup_observed_messages set review_due_at = now() - interval '1 minute'
 where external_id in ('h-1', 'h-2');
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
do $$ begin perform public.eva_warmup_observed_purge(15); end $$;
reset role;
select ok((select not agent_paused and paused_by = 'none' from public.conversations
            where id = 'a9000000-0000-4000-8000-000000000072'),
  'prazo vencido despausa a conversa que o hold pausou');
select ok((select agent_paused and paused_by = 'human' from public.conversations
            where id = 'a9000000-0000-4000-8000-000000000073'),
  'pausa manual do atendente continua depois da revisão');
select is((select count(*)::integer from private.eva_warmup_observed_messages
            where external_id in ('h-1', 'h-2') and review_status = 'customer'), 2,
  'os dois itens fecham como cliente');

select * from finish();
rollback;
