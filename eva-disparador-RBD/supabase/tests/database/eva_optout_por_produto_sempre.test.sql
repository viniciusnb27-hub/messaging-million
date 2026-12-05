-- 20261031241700 (decisão do dono, 29/10): SAIR vale por produto. SAIR numa conversa da
-- MobiMedical bloqueia a MobiMedical e não bloqueia outro produto; supressão antiga sem produto
-- bloqueia tudo. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('f7a00000-0000-4000-8000-000000000001', 'f7a-dono@example.invalid'),
  ('f7a00000-0000-4000-8000-000000000002', 'f7a-vendedor@example.invalid')
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('f7a00000-0000-4000-8000-000000000001', 'Dono', true),
  ('f7a00000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('f7a00000-0000-4000-8000-000000000001', 'c_level'::public.app_role),
  ('f7a00000-0000-4000-8000-000000000001', 'admin'::public.app_role)
on conflict do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('f7a10000-0000-4000-8000-000000000001', 'F7 produto', 'f7a-optout-produto', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('f7a10000-0000-4000-8000-000000000001', 'f7a00000-0000-4000-8000-000000000001', 'operator', true),
  ('f7a10000-0000-4000-8000-000000000001', 'f7a00000-0000-4000-8000-000000000002', 'seller', true);
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('f7a20000-0000-4000-8000-000000000001', 'Tele', 'f7a00000-0000-4000-8000-000000000001', 0,
   'f7a10000-0000-4000-8000-000000000001', 'MOBIMEDICAL'),
  ('f7a20000-0000-4000-8000-000000000002', 'Free', 'f7a00000-0000-4000-8000-000000000001', 1,
   'f7a10000-0000-4000-8000-000000000001', 'FREEMOBI');
insert into public.agents(id, user_id, empresa_id, name, type, status, crm_pipeline_id) values
  ('f7a30000-0000-4000-8000-000000000001', 'f7a00000-0000-4000-8000-000000000001',
   'f7a10000-0000-4000-8000-000000000001', 'Agente Mobi', 'receptive', 'active',
   'f7a20000-0000-4000-8000-000000000001'),
  ('f7a30000-0000-4000-8000-000000000002', 'f7a00000-0000-4000-8000-000000000001',
   'f7a10000-0000-4000-8000-000000000001', 'Agente Free', 'receptive', 'active',
   'f7a20000-0000-4000-8000-000000000002');
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('f7a40000-0000-4000-8000-000000000001', 'f7a00000-0000-4000-8000-000000000001',
   'Chip Mobi', 'f7achipmobi', 'uazapi', 'connected'),
  ('f7a40000-0000-4000-8000-000000000002', 'f7a00000-0000-4000-8000-000000000001',
   'Chip Free', 'f7achipfree', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('f7a40000-0000-4000-8000-000000000001', 'f7a10000-0000-4000-8000-000000000001', 'MOBIMEDICAL'),
  ('f7a40000-0000-4000-8000-000000000002', 'f7a10000-0000-4000-8000-000000000001', 'FREEMOBI');
-- P conversou com a MobiMedical; Q conversou com a FreeMobi e tem supressão antiga (sem produto).
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('f7a50000-0000-4000-8000-000000000001', 'f7a30000-0000-4000-8000-000000000001',
   'f7a40000-0000-4000-8000-000000000001', 'f7a10000-0000-4000-8000-000000000001', '5541966610001', 'active'),
  ('f7a50000-0000-4000-8000-000000000002', 'f7a30000-0000-4000-8000-000000000002',
   'f7a40000-0000-4000-8000-000000000002', 'f7a10000-0000-4000-8000-000000000001', '5541966610002', 'active');
insert into public.messages(conversation_id, role, content) values
  ('f7a50000-0000-4000-8000-000000000001', 'user', 'Oi'),
  ('f7a50000-0000-4000-8000-000000000002', 'user', 'Oi');
set local session_replication_role = origin;

insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('f7a10000-0000-4000-8000-000000000001', 'all', 'Opt-out antigo', 'pgtap',
  encode(extensions.digest('5541966610002', 'sha256'), 'hex'));

-- ── SAIR grava o produto da conversa, sem depender da flag ───────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.optout_por_produto'),
  false, 'a flag antiga segue desligada');
select is(private.eva_optout_conversation_product('f7a10000-0000-4000-8000-000000000001',
  'f7a50000-0000-4000-8000-000000000001', null), 'MOBIMEDICAL', 'produto da conversa = pipeline do agente');
select is((private.eva_record_inbound_optout_core(
  'f7a10000-0000-4000-8000-000000000001', 'f7a50000-0000-4000-8000-000000000001', null,
  '5541966610001', 'Solicitação de não receber comunicações.', 'pgtap', repeat('e', 64))->>'product_key'),
  'MOBIMEDICAL', 'SAIR na conversa da MobiMedical grava o produto MobiMedical');
select is((select product_key from public.crm_contact_suppressions
            where empresa_id = 'f7a10000-0000-4000-8000-000000000001' and active
              and destination_hash = encode(extensions.digest('5541966610001', 'sha256'), 'hex')),
  'MOBIMEDICAL', 'supressão gravada só para a MobiMedical');

-- ── Bloqueio por produto ─────────────────────────────────────────────────────────────────
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610001', 'MOBIMEDICAL'), true,
  'SAIR na MobiMedical bloqueia a MobiMedical');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610001', 'FREEMOBI'), false,
  'SAIR na MobiMedical NÃO bloqueia outro produto');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610001', null), true,
  'envio sem produto conhecido: qualquer supressão bloqueia');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610002', 'MOBIMEDICAL'), true,
  'supressão antiga sem produto bloqueia a MobiMedical');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610002', 'FREEMOBI'), true,
  'supressão antiga sem produto bloqueia a FreeMobi (tudo)');

-- ── Faixa transacional: produto do chip do envio ─────────────────────────────────────────
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'f7a10000-0000-4000-8000-000000000001', 'teste f7a') on conflict do nothing;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f7a10000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true);
insert into private.eva_whatsapp_transactional_settings(empresa_id, test_mode)
values ('f7a10000-0000-4000-8000-000000000001', false);
create function pg_temp.tx(p_destination text, p_device uuid) returns text language sql as $$
  select private.eva_whatsapp_transactional_decide(p_device, p_destination, 'lembrete_consulta',
    'sistema', null,
    (((now() at time zone 'America/Sao_Paulo')::date + 1) + time '12:00') at time zone 'America/Sao_Paulo')->>'code'
$$;
select is(pg_temp.tx('5541966610001', 'f7a40000-0000-4000-8000-000000000001'), 'destination_opted_out',
  'faixa: SAIR na MobiMedical barra o envio pelo chip da MobiMedical');
select is(pg_temp.tx('5541966610001', 'f7a40000-0000-4000-8000-000000000002'), 'allowed',
  'faixa: SAIR na MobiMedical não barra o chip da FreeMobi');
select is(pg_temp.tx('5541966610002', 'f7a40000-0000-4000-8000-000000000002'), 'destination_opted_out',
  'faixa: supressão antiga sem produto barra todos os chips');

-- ── Lista da Diretoria ───────────────────────────────────────────────────────────────────
set local role authenticated;
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"f7a00000-0000-4000-8000-000000000001"}', true);
select is(jsonb_array_length(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
  null, null, 50) -> 'items'), 2, 'lista: todos os produtos');
select is(jsonb_array_length(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
  'freemobi', null, 50) -> 'items'), 1, 'lista da FreeMobi: só o opt-out de todos os produtos');
select is(jsonb_array_length(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
  'MOBIMEDICAL', null, 50) -> 'items'), 2, 'lista da MobiMedical: o da MobiMedical e o de todos');
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"f7a00000-0000-4000-8000-000000000002"}', true);

-- ── Blacklist da EVA (20261031241800, contrato da tela blacklist-eva.ts) ─────────────────
select throws_ok($$select public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '41966610003', 'FREEMOBI', 'Pedido por telefone')$$, '42501', 'blacklist_denied',
  'blacklist: vendedor não inclui (recusa no banco)');
select throws_ok($$select public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001', null, null, 50)$$,
  '42501', 'blacklist_denied', 'blacklist: vendedor não lista');
select is((public.eva_blacklist_check('f7a10000-0000-4000-8000-000000000001', '5541966610001')->>'blocked'),
  'true', 'selo: membro vê que o contato está bloqueado');
select set_config('request.jwt.claims',
  '{"role":"authenticated","sub":"f7a00000-0000-4000-8000-000000000001"}', true);
select is((public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '(41) 96661-0003', 'freemobi', 'Pedido por telefone')->>'created'), 'true',
  'blacklist: Diretoria inclui número só na FreeMobi');
select is((public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '41966610003', 'FREEMOBI', 'Pedido por telefone')->>'created'), 'false', 'blacklist: incluir de novo não duplica');
select throws_ok($$select public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '123', null, 'Pedido por telefone')$$, '22023', 'blacklist_phone_invalid', 'blacklist: número inválido');
select throws_ok($$select public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '41966610004', 'NAOEXISTE', 'Pedido por telefone')$$, '22023', 'blacklist_product_invalid',
  'blacklist: produto que a empresa não tem');
select ok((select bool_or(item ->> 'phone' = '5541966610003' and item ->> 'product_code' = 'FREEMOBI'
                          and (item ->> 'removable')::boolean)
             from jsonb_array_elements(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
               'FREEMOBI', null, 50) -> 'items') item), 'blacklist: lista da FreeMobi mostra o incluído, liberável');
select ok((select bool_or(item ->> 'phone' = '5541966610001' and not (item ->> 'removable')::boolean)
             from jsonb_array_elements(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
               null, null, 50) -> 'items') item), 'blacklist: SAIR do contato aparece e não é liberável');
select is(jsonb_array_length(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
  null, '0003', 50) -> 'items'), 1, 'blacklist: busca pelo número');
select ok(jsonb_array_length(public.eva_blacklist_list('f7a10000-0000-4000-8000-000000000001',
  null, null, 50) -> 'products') = 2, 'blacklist: produtos da empresa para o filtro');
select is((public.eva_blacklist_check('f7a10000-0000-4000-8000-000000000001', '5541966610003')->'products'),
  '["FREEMOBI"]'::jsonb, 'selo: incluído só na FreeMobi');
select throws_ok(format($$select public.eva_blacklist_remove('f7a10000-0000-4000-8000-000000000001', %L, 'Liberar teste')$$,
  (select item ->> 'id' from jsonb_array_elements(public.eva_blacklist_list(
     'f7a10000-0000-4000-8000-000000000001', null, '0001', 50) -> 'items') item limit 1)),
  '42501', 'blacklist_not_removable', 'blacklist: o SAIR do próprio contato não sai por aqui');
select is((public.eva_blacklist_remove('f7a10000-0000-4000-8000-000000000001',
  (public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001', '41966610003', 'FREEMOBI', 'x x x')->>'id')::uuid,
  'Cliente pediu para voltar')->>'removed'), 'true', 'blacklist: Diretoria libera o que incluiu');
select is((public.eva_blacklist_check('f7a10000-0000-4000-8000-000000000001', '5541966610003')->>'blocked'),
  'false', 'liberado: o número sai da blacklist');
select is((public.eva_blacklist_add('f7a10000-0000-4000-8000-000000000001',
  '41966610003', 'FREEMOBI', 'Pediu de novo')->>'created'), 'true', 'blacklist: incluir de novo depois de liberar');
reset role;
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610003', 'FREEMOBI'), true, 'incluído na FreeMobi bloqueia a FreeMobi');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610003', 'MOBIMEDICAL'), false,
  'incluído na FreeMobi não bloqueia a MobiMedical');
select is((select count(*)::int from public.eva_event_ledger
            where empresa_id = 'f7a10000-0000-4000-8000-000000000001' and event_type = 'lgpd.blacklist.removed'), 1,
  'blacklist: a liberação fica registrada (LGPD)');
select is((select remove_reason from private.eva_blacklist_eva_entries entry
            join public.crm_contact_suppressions s on s.id = entry.suppression_id
           where s.destination_hash = encode(extensions.digest('5541966610003', 'sha256'), 'hex')),
  null, 'reincluído: o registro volta a valer');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610001', 'MOBIMEDICAL'), true,
  'o SAIR/LGPD continua bloqueando sempre');

-- ── SAIR por chip cujo produto difere do funil (na dúvida, bloqueia) ─────────────────────
-- R conversou com o Agente Mobi (funil MOBIMEDICAL) pelo Chip Free (chip FREEMOBI).
set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status) values
  ('f7a50000-0000-4000-8000-000000000005', 'f7a30000-0000-4000-8000-000000000001',
   'f7a40000-0000-4000-8000-000000000002', 'f7a10000-0000-4000-8000-000000000001', '5541966610005', 'active');
insert into public.messages(conversation_id, role, content) values
  ('f7a50000-0000-4000-8000-000000000005', 'user', 'Oi');
set local session_replication_role = origin;
select is((private.eva_record_inbound_optout_core(
  'f7a10000-0000-4000-8000-000000000001', 'f7a50000-0000-4000-8000-000000000005', null,
  '5541966610005', 'Solicitação de não receber comunicações.', 'pgtap', repeat('r', 64))->'product_keys'),
  '["MOBIMEDICAL", "FREEMOBI"]'::jsonb, 'SAIR grava o produto do funil E o do chip');
select is(pg_temp.tx('5541966610005', 'f7a40000-0000-4000-8000-000000000002'), 'destination_opted_out',
  'faixa: SAIR pelo chip da FreeMobi em conversa do funil MobiMedical barra o mesmo chip');
select is(private.eva_contact_whatsapp_blocked_for_product(
  'f7a10000-0000-4000-8000-000000000001', '5541966610005', 'MOBIMEDICAL'), true,
  'o mesmo SAIR barra o produto do funil');
-- SAIR sem conversa (sem atendente): não dá para saber o produto, vale para todos.
select is((private.eva_record_inbound_optout_core(
  'f7a10000-0000-4000-8000-000000000001', null, 'f7a40000-0000-4000-8000-000000000001',
  '5541966610006', 'Solicitação de não receber comunicações.', 'pgtap', repeat('s', 64))->>'scope'),
  'all_products', 'SAIR sem conversa vale para todos os produtos');
select is(pg_temp.tx('5541966610006', 'f7a40000-0000-4000-8000-000000000002'), 'destination_opted_out',
  'faixa: SAIR sem conversa barra qualquer chip');

-- ── Permissões ───────────────────────────────────────────────────────────────────────────
select ok(not has_function_privilege('anon', 'public.eva_blacklist_list(uuid,text,text,integer)', 'execute'),
  'anon não lista');
select ok(not has_function_privilege('authenticated',
  'public.eva_whatsapp_contact_blocked_for_product(uuid,text,text)', 'execute'),
  'authenticated não chama a checagem por produto');
select ok(has_function_privilege('service_role',
  'public.eva_whatsapp_contact_blocked_for_product(uuid,text,text)', 'execute'),
  'service_role chama a checagem por produto');

select * from finish();
rollback;
