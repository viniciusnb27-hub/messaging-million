-- Voz econômica (migrations 20261028530000 e 20261028530100). Dados sintéticos, tudo volta no
-- rollback; nenhuma chamada a provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password,
  email_confirmed_at, raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values
  ('e9100000-0000-4000-8000-000000000001', '00000000-0000-0000-0000-000000000000', 'authenticated',
   'authenticated', 'voz-owner@example.invalid', 'not-used', now(),
   '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now()),
  ('e9100000-0000-4000-8000-000000000002', '00000000-0000-0000-0000-000000000000', 'authenticated',
   'authenticated', 'voz-outsider@example.invalid', 'not-used', now(),
   '{"provider":"email","providers":["email"]}'::jsonb, '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles(id, name, active) values
  ('e9100000-0000-4000-8000-000000000001', 'Voz owner', true),
  ('e9100000-0000-4000-8000-000000000002', 'Voz outsider', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values ('e9100000-0000-4000-8000-000000000001', 'c_level');
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'e9100000-0000-4000-8000-000000000001', 'Synthetic voice owner');
insert into public.crm_empresas(id, name, slug)
values ('e9100000-0000-4000-8000-000000000010', 'Voz fixture', 'voz-fixture');
insert into public.devices (id, user_id, name, instance_name, status)
values ('e9100000-0000-4000-8000-000000000020', 'e9100000-0000-4000-8000-000000000001',
        'Voz device', 'voz-device', 'connected');
insert into public.crm_empresa_members (empresa_id, user_id, role)
select id, 'e9100000-0000-4000-8000-000000000001', 'admin' from public.crm_empresas where slug = 'yatta-comercial'
on conflict (empresa_id, user_id) do nothing;
insert into public.device_empresa_assignments (device_id, empresa_id)
select 'e9100000-0000-4000-8000-000000000020', id from public.crm_empresas where slug = 'yatta-comercial';
insert into public.agents (id, user_id, name, status)
values ('e9100000-0000-4000-8000-000000000030', 'e9100000-0000-4000-8000-000000000001',
        'Voz agent', 'active');
insert into public.agent_devices (agent_id, device_id, lifecycle)
values ('e9100000-0000-4000-8000-000000000030', 'e9100000-0000-4000-8000-000000000020', 'active');
insert into public.conversations (id, agent_id, device_id, contact_number, status)
values
  ('e9100000-0000-4000-8000-000000000041', 'e9100000-0000-4000-8000-000000000030',
   'e9100000-0000-4000-8000-000000000020', '5500000000001', 'active'),
  ('e9100000-0000-4000-8000-000000000042', 'e9100000-0000-4000-8000-000000000030',
   'e9100000-0000-4000-8000-000000000020', '5500000000002', 'active');

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.act_as_service() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  select set_config('request.jwt.claim.sub', '', true);
  select set_config('request.jwt.claim.role', 'service_role', true);
$$;

-- ── Grants ──────────────────────────────────────────────────────────────────────────────────
select extensions.ok(
  (select bool_and(has_function_privilege('service_role', s, 'EXECUTE')
                   and not has_function_privilege('anon', s, 'EXECUTE')
                   and not has_function_privilege('authenticated', s, 'EXECUTE'))
   from unnest(array[
     'public.eva_voice_economy_settings_read(uuid)',
     'public.eva_voice_library_ready_list(uuid)',
     'public.eva_voice_library_render_queue(integer)',
     'public.eva_voice_library_item_audio(uuid)',
     'public.eva_voice_economy_gate(uuid,uuid,integer,text,text)',
     'public.eva_voice_economy_record(uuid,uuid,text,integer,uuid)',
     'public.eva_voice_library_promote_generated(text,text,text,text,integer,text,text)'
   ]) s),
  'funções do serviço só para o service_role');
select extensions.ok(
  (select bool_and(has_function_privilege('authenticated', s, 'EXECUTE')
                   and not has_function_privilege('anon', s, 'EXECUTE'))
   from unnest(array[
     'public.eva_voice_economy_overview(uuid)',
     'public.eva_voice_cost_report(uuid,integer)',
     'public.eva_voice_library_admin_list(uuid)',
     'public.eva_voice_economy_configure(uuid,text,boolean,text,integer,integer,integer,integer,integer,uuid[])',
     'public.eva_voice_library_item_action(uuid,text)'
   ]) s),
  'funções do painel: navegador sim, anônimo não');
select extensions.ok(
  (select bool_and(c.relrowsecurity and not has_table_privilege('authenticated', c.oid, 'SELECT'))
   from pg_class c
   where c.oid in ('private.eva_voice_economy_settings'::regclass,
                   'private.eva_voice_reply_usage_daily'::regclass,
                   'private.eva_voice_reply_conversation_state'::regclass,
                   'private.eva_voice_reply_candidates'::regclass)),
  'tabelas novas com RLS e sem acesso do navegador');

-- ── Biblioteca das 50 ───────────────────────────────────────────────────────────────────────
select extensions.is(
  (select count(*)::integer from private.eva_product_voice_response_library
    where source_version = 'voz-economica-2026-10-28' and approval_status = 'approved'
      and voice_status = 'pending'),
  62, '62 respostas aprovadas aguardando geração de áudio');
select extensions.is(
  (select count(distinct category)::integer from private.eva_product_voice_response_library
    where source_version = 'voz-economica-2026-10-28'),
  14, 'catorze categorias cobertas');
select extensions.is(
  (select count(*)::integer from private.eva_product_voice_response_library
    where source_version = 'voz-economica-2026-10-28'
      and (approved_text ~* 'https?://|www\.|@' or char_length(approved_text) > 240
           or content_sha256 <> encode(digest(approved_text, 'sha256'), 'hex'))),
  0, 'textos genéricos: sem link, no limite e com hash do texto');
select extensions.is(
  (select count(*)::integer from private.eva_product_voice_response_library
    where source_version = 'mobimedical-2026-08-31' and approval_status = 'approved'
      and voice_status <> 'ready'),
  0, 'textos antigos sem áudio foram aposentados');

-- ── Serviço: porta de economia ──────────────────────────────────────────────────────────────
select pg_temp.act_as_service();
select extensions.is(
  public.eva_voice_economy_settings_read('e9100000-0000-4000-8000-000000000010')->>'maxNewAudiosPerDay',
  '50', 'teto padrão: 50 áudios novos por dia');
select extensions.is(
  public.eva_voice_economy_settings_read('e9100000-0000-4000-8000-000000000010')->>'voiceChosen',
  'false', 'voz ainda não escolhida');
select extensions.is(
  (public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000041', 120)->>'allowed')::boolean,
  true, 'resposta curta dentro dos tetos passa');
select extensions.is(
  public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000041', 500)->>'reason',
  'seconds_cap', 'texto acima do teto de segundos vai para texto');

select public.eva_voice_economy_record('e9100000-0000-4000-8000-000000000010',
  'e9100000-0000-4000-8000-000000000041', 'generated', 120);
select extensions.is(
  public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000041', 100)->>'reason',
  'conversation_cap', '1 áudio novo a cada N mensagens: logo depois fica em texto');
select public.eva_voice_economy_record('e9100000-0000-4000-8000-000000000010',
  'e9100000-0000-4000-8000-000000000041', 'text', 0);
select public.eva_voice_economy_record('e9100000-0000-4000-8000-000000000010',
  'e9100000-0000-4000-8000-000000000041', 'library', 80,
  (select id from private.eva_product_voice_response_library limit 1));
select extensions.is(
  (public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000041', 100)->>'allowed')::boolean,
  true, 'depois de N-1 mensagens sem áudio novo, libera de novo');
select extensions.is(
  (public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000042', 100)->>'allowed')::boolean,
  true, 'outra conversa não é afetada');

-- Teto diário e de caracteres, configurados pelo dono.
select pg_temp.act_as('e9100000-0000-4000-8000-000000000001');
select extensions.lives_ok(
  $$select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010',
      'Teste dos tetos', null, null, 1, 1, 20, 5000, 3)$$,
  'dono ajusta os tetos');
select pg_temp.act_as_service();
select extensions.is(
  public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000042', 100)->>'reason',
  'daily_cap', 'teto de áudios novos por dia (1 já usado hoje)');
select extensions.is(
  public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000042', 300)->>'reason',
  'seconds_cap', 'vinte segundos limitam o texto a duzentos e oitenta caracteres');

-- ── Candidatos: repetição vira biblioteca ───────────────────────────────────────────────────
select pg_temp.act_as('e9100000-0000-4000-8000-000000000001');
select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010',
  'Subir tetos para o teste', null, null, 100, 1, 60, 500000, 2);
select pg_temp.act_as_service();
select extensions.is(
  (public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000041', 60, repeat('a', 64),
     'Resposta genérica de teste sobre horário.')->>'promote')::boolean,
  false, 'primeira vez: ainda não promove');
select extensions.is(
  (public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
     'e9100000-0000-4000-8000-000000000042', 60, repeat('a', 64),
     'Resposta genérica de teste sobre horário.')->>'promote')::boolean,
  true, 'repetida em outra conversa (N=2): promove');
select extensions.isnt(
  public.eva_voice_library_promote_generated(repeat('a', 64),
    'Resposta genérica de teste sobre horário.', 'MOBIMEDICAL/auto_x/y.ogg', repeat('b', 64),
    1000, 'voz-teste-12345', 'eleven_flash_v2_5'),
  null, 'promoção cria o item na biblioteca');
select extensions.is(
  (select count(*)::integer from private.eva_product_voice_response_library
    where origin = 'auto' and voice_status = 'ready'),
  1, 'item automático já nasce pronto');
select extensions.is(
  public.eva_voice_library_promote_generated(repeat('a', 64),
    'Resposta genérica de teste sobre horário.', 'MOBIMEDICAL/auto_x/y.ogg', repeat('b', 64),
    1000, 'voz-teste-12345', 'eleven_flash_v2_5'),
  null, 'promover duas vezes não duplica');
select public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010',
  'e9100000-0000-4000-8000-000000000041', 60, repeat('c', 64),
  'Texto com numero 123 e dado pessoal.');
select extensions.is(
  (select count(*)::integer from private.eva_voice_reply_candidates where text_sha256 = repeat('c', 64)),
  0, 'texto com número não vira candidato');
select extensions.is(
  jsonb_array_length(public.eva_voice_library_ready_list('e9100000-0000-4000-8000-000000000010')),
  1, 'lista pronta traz só o que tem áudio');

-- ── Painel ──────────────────────────────────────────────────────────────────────────────────
select pg_temp.act_as('e9100000-0000-4000-8000-000000000001');
select extensions.is(
  (public.eva_voice_cost_report('e9100000-0000-4000-8000-000000000010')#>>'{today,generated}')::integer,
  1, 'painel: um áudio gerado hoje');
select extensions.is(
  (public.eva_voice_cost_report('e9100000-0000-4000-8000-000000000010')#>>'{today,library}')::integer,
  1, 'painel: um áudio da biblioteca hoje');
select extensions.is(
  (public.eva_voice_cost_report('e9100000-0000-4000-8000-000000000010')#>>'{today,generatedChars}')::integer,
  120, 'painel: caracteres gerados por dia');
select extensions.is(
  jsonb_array_length(public.eva_voice_library_admin_list('e9100000-0000-4000-8000-000000000010')),
  63, 'lista do painel: 62 da biblioteca e 1 automática');
select extensions.is(
  (select count(*)::integer from jsonb_array_elements(
     public.eva_voice_economy_overview('e9100000-0000-4000-8000-000000000010')->'products') p
    where p->>'code' = 'MOBIMEDICAL'),
  1, 'painel: produto com a contagem da biblioteca');

select extensions.is(
  public.eva_voice_library_item_action(
    (select id from private.eva_product_voice_response_library where origin = 'auto'), 'regenerate'),
  true, 'pedir novo áudio recoloca na fila');
select extensions.is(
  (select voice_status from private.eva_product_voice_response_library where origin = 'auto'),
  'pending', 'item voltou para pendente');
select extensions.is(
  public.eva_voice_library_item_action(
    (select id from private.eva_product_voice_response_library where origin = 'auto'), 'remove'),
  true, 'remover aposenta o item');
select extensions.is(
  (select approval_status from private.eva_product_voice_response_library where origin = 'auto'),
  'retired', 'removido fica aposentado, não apagado');
select extensions.throws_ok(
  $$select public.eva_voice_library_item_action(gen_random_uuid(), 'apagar')$$,
  '22023', 'voice_library_action_invalid', 'ação desconhecida é recusada');
select extensions.throws_ok(
  $$select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010', '', null, null, 10)$$,
  '22023', 'voice_economy_reason_required', 'ajuste exige motivo');
select extensions.throws_ok(
  $$select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010',
      'Teste', null, 'voz inválida!')$$,
  '22023', 'voice_economy_voice_invalid', 'identificador de voz inválido é recusado');

-- Voz escolhida pelo botão "usar esta voz" marca a escolha.
select extensions.lives_ok(
  $$select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010',
      'Escolha da voz no cartão', false, 'voz-teste-12345')$$,
  'dono escolhe a voz');
select pg_temp.act_as_service();
select extensions.is(
  public.eva_voice_economy_settings_read('e9100000-0000-4000-8000-000000000010')->>'voiceChosen',
  'true', 'voz escolhida registrada');
select extensions.is(
  public.eva_voice_economy_settings_read('e9100000-0000-4000-8000-000000000010')->>'voiceId',
  'voz-teste-12345', 'voz gravada no ajuste da resposta em voz');

select extensions.is(
  public.eva_voice_economy_settings_read('e9100000-0000-4000-8000-000000000010')->>'modelId',
  'eleven_v4', 'modelo padrão é o Eleven v4');
select extensions.is(
  (select config->>'voice_id' from private.eva_feature_flag_defaults where flag_key = 'eva.voice_reply'),
  'RGymW84CSmfVugnA5tvA', 'voz padrão da MobiMedical: Roberta');

-- Quem não é o dono não lê nem altera.
select pg_temp.act_as('e9100000-0000-4000-8000-000000000002');
select extensions.throws_ok(
  $$select public.eva_voice_cost_report('e9100000-0000-4000-8000-000000000010')$$,
  '42501', 'voice_economy_owner_required', 'não-dono não lê o custo');
select extensions.throws_ok(
  $$select public.eva_voice_economy_configure('e9100000-0000-4000-8000-000000000010', 'x', true)$$,
  '42501', 'voice_economy_owner_required', 'não-dono não altera');
select extensions.throws_ok(
  $$select public.eva_voice_economy_gate('e9100000-0000-4000-8000-000000000010', null, 10)$$,
  '42501', 'service_role_required', 'navegador não chama a porta de economia');

select * from extensions.finish();
rollback;
