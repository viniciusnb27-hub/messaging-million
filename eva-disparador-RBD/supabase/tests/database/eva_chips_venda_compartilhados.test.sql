-- 20261118100000/20261118100100/20261118100200_eva_chips_venda_*: chips compartilhados entre os
-- agentes de venda, contador e teto diário por chip (com a rampa por chip), roteamento da resposta,
-- sync do grupo e escopo em lote.
-- Fixtures sintéticas, desfeitas no rollback; nenhum provedor, mensagem ou fila real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c7000000-0000-4000-8000-0000000000c1', 'chips-venda-dono@example.invalid'),
  ('c7000000-0000-4000-8000-000000000002', 'chips-venda-vendedor@example.invalid');
insert into public.profiles(id, name, active) values
  ('c7000000-0000-4000-8000-0000000000c1', 'Dono', true),
  ('c7000000-0000-4000-8000-000000000002', 'Vendedor', true)
on conflict (id) do update set active = true;
insert into public.user_roles(user_id, role) values
  ('c7000000-0000-4000-8000-0000000000c1', 'c_level'::public.app_role),
  ('c7000000-0000-4000-8000-000000000002', 'seller'::public.app_role);
delete from private.eva_c_level_owner;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'c7000000-0000-4000-8000-0000000000c1', 'Synthetic shared sales chips owner');
insert into public.crm_empresas(id, name, slug, active) values
  ('c7100000-0000-4000-8000-000000000001', 'Chips de venda', 'chips-de-venda', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-0000000000c1', 'admin', true),
  ('c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-000000000002', 'seller', true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.pipelines(id, name, owner_id, position, empresa_id, product_key) values
  ('c7150000-0000-4000-8000-000000000001', 'Chips de venda MobiMedical',
   'c7000000-0000-4000-8000-0000000000c1', 0, 'c7100000-0000-4000-8000-000000000001', 'MOBIMEDICAL');

-- D1: chip de venda compartilhado. D2: chip de OTP. D3: chip só de recebimento.
-- D4: chip novo do grupo, sem agente. D5: chip em quarentena.
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c7300000-0000-4000-8000-0000000000d1', 'c7000000-0000-4000-8000-0000000000c1', 'Venda 1', 'chipsvenda-d1', 'uazapi', 'connected', '5541900000071'),
  ('c7300000-0000-4000-8000-0000000000d2', 'c7000000-0000-4000-8000-0000000000c1', 'OTP', 'chipsvenda-d2', 'uazapi', 'connected', '5541900000072'),
  ('c7300000-0000-4000-8000-0000000000d3', 'c7000000-0000-4000-8000-0000000000c1', 'Recebe', 'chipsvenda-d3', 'uazapi', 'connected', '5541900000073'),
  ('c7300000-0000-4000-8000-0000000000d4', 'c7000000-0000-4000-8000-0000000000c1', 'Venda 2', 'chipsvenda-d4', 'uazapi', 'connected', '5541900000074'),
  ('c7300000-0000-4000-8000-0000000000d5', 'c7000000-0000-4000-8000-0000000000c1', 'Quarentena', 'chipsvenda-d5', 'uazapi', 'connected', '5541900000075');
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by, product_key)
select d, 'c7100000-0000-4000-8000-000000000001', 'c7000000-0000-4000-8000-0000000000c1', 'MOBIMEDICAL'
  from unnest(array[
    'c7300000-0000-4000-8000-0000000000d1', 'c7300000-0000-4000-8000-0000000000d2',
    'c7300000-0000-4000-8000-0000000000d3', 'c7300000-0000-4000-8000-0000000000d4',
    'c7300000-0000-4000-8000-0000000000d5']::uuid[]) d;
insert into private.eva_chip_pool_members(device_id, empresa_id, stage) values
  ('c7300000-0000-4000-8000-0000000000d5', 'c7100000-0000-4000-8000-000000000001', 'quarentena');

insert into public.agents(id, user_id, name, type, status, empresa_id, crm_pipeline_id, restrictions) values
  ('c7400000-0000-4000-8000-0000000000a1', 'c7000000-0000-4000-8000-0000000000c1', 'Vendas MEI', 'prospecting', 'active',
   'c7100000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001', null),
  ('c7400000-0000-4000-8000-0000000000a2', 'c7000000-0000-4000-8000-0000000000c1', 'Vendas B2B', 'prospecting', 'active',
   'c7100000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001', null),
  ('c7400000-0000-4000-8000-0000000000a3', 'c7000000-0000-4000-8000-0000000000c1', 'Receptivo', 'receptive', 'active',
   'c7100000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001', null),
  ('c7400000-0000-4000-8000-0000000000a4', 'c7000000-0000-4000-8000-0000000000c1', 'OTP', 'receptive', 'active',
   'c7100000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001', 'PATIENT_SELF_REGISTRATION_OTP_ONLY');
insert into public.agent_devices(agent_id, device_id, daily_limit, lifecycle) values
  ('c7400000-0000-4000-8000-0000000000a1', 'c7300000-0000-4000-8000-0000000000d1', 200, 'active'),
  ('c7400000-0000-4000-8000-0000000000a3', 'c7300000-0000-4000-8000-0000000000d1', 200, 'active'),
  ('c7400000-0000-4000-8000-0000000000a4', 'c7300000-0000-4000-8000-0000000000d2', 200, 'active'),
  ('c7400000-0000-4000-8000-0000000000a3', 'c7300000-0000-4000-8000-0000000000d3', 200, 'active');

create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Recusado: ' || p_message);
  end;
  raise exception 'A recusa esperada não aconteceu: %', p_message;
end; $$;
create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.reserve(p_limit integer) returns boolean language sql as $$
  select (public.eva_reserve_device_send_capacity('c7300000-0000-4000-8000-0000000000d1', p_limit)->>'reserved')::boolean;
$$;

-- ── 1. Flag desligada: nada muda ─────────────────────────────────────────────────────────
select extensions.is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.chips_venda_compartilhados'),
  false, 'a flag eva.chips_venda_compartilhados nasce desligada');
select extensions.ok(
  not has_function_privilege('anon', 'public.eva_sales_chip_pool_sync(uuid,text,text)', 'EXECUTE')
  and not has_function_privilege('anon', 'public.eva_whatsapp_campaign_reply_authorize_all_devices(uuid,uuid,timestamptz,integer,text,text)', 'EXECUTE'),
  'as portas novas não abrem para anon');

select pg_temp.act_as('c7000000-0000-4000-8000-0000000000c1');
select pg_temp.expect_error(
  $q$select public.save_agent_device_pool('c7400000-0000-4000-8000-0000000000a2',
    '[{"device_id":"c7300000-0000-4000-8000-0000000000d1","weight":1,"daily_limit":3}]'::jsonb)$q$,
  'Device already belongs to another active agent');
select extensions.throws_ok(
  $q$insert into public.agent_devices(agent_id, device_id, lifecycle)
    values ('c7400000-0000-4000-8000-0000000000a2', 'c7300000-0000-4000-8000-0000000000d1', 'active')$q$,
  '23505', 'active_agent_device_type_binding_conflict',
  'flag desligada: escrita direta também recusa o segundo agente de prospecção');
select pg_temp.expect_error(
  $q$select public.eva_sales_chip_pool_sync('c7100000-0000-4000-8000-000000000001',
    'sync-chips-venda-0001', 'Dono liga os chips de venda')$q$,
  'sales_chip_pool_sync_disabled');

-- ── 2. Flag ligada: dois agentes de prospecção no mesmo chip ─────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c7100000-0000-4000-8000-000000000001', 'eva.chips_venda_compartilhados', true);
select extensions.lives_ok(
  $q$select public.save_agent_device_pool('c7400000-0000-4000-8000-0000000000a2',
    '[{"device_id":"c7300000-0000-4000-8000-0000000000d1","weight":1,"daily_limit":3}]'::jsonb)$q$,
  'flag ligada: o segundo agente de prospecção entra no chip');
select extensions.is(
  (select count(*)::integer from public.agent_devices b join public.agents a on a.id = b.agent_id
    where b.device_id = 'c7300000-0000-4000-8000-0000000000d1' and b.lifecycle = 'active'
      and a.type = 'prospecting'),
  2, 'dois agentes de prospecção ativos no mesmo chip');
insert into public.agents(id, user_id, name, type, status, empresa_id, crm_pipeline_id) values
  ('c7400000-0000-4000-8000-0000000000a5', 'c7000000-0000-4000-8000-0000000000c1', 'Receptivo 2', 'receptive', 'active',
   'c7100000-0000-4000-8000-000000000001', 'c7150000-0000-4000-8000-000000000001');
select extensions.throws_ok(
  $q$insert into public.agent_devices(agent_id, device_id, lifecycle)
    values ('c7400000-0000-4000-8000-0000000000a5', 'c7300000-0000-4000-8000-0000000000d1', 'active')$q$,
  '23505', 'active_agent_device_type_binding_conflict',
  'flag ligada: receptivo continua único no chip');

-- ── 3. Os dois agentes somam no mesmo contador do chip ───────────────────────────────────
-- Cada reserva passa o daily_limit do vínculo de quem reserva (MEI 200, B2B 3), mas o contador é
-- um só por chip e dia, e com a flag ligada o teto é o do chip: o menor daily_limit entre os
-- vínculos de prospecção ativos (20261118100200).
select extensions.ok(pg_temp.reserve(200), 'reserva 1 pelo vínculo do MEI');
select extensions.ok(pg_temp.reserve(3), 'reserva 2 pelo vínculo do B2B');
select extensions.ok(pg_temp.reserve(200), 'reserva 3 pelo vínculo do MEI');
select extensions.is(
  (select count(*)::integer from public.device_daily_usage
    where device_id = 'c7300000-0000-4000-8000-0000000000d1'),
  1, 'um só contador para o chip, qualquer que seja o agente');
select extensions.is(
  (select sent_count from public.device_daily_usage
    where device_id = 'c7300000-0000-4000-8000-0000000000d1'
      and day = (now() at time zone 'America/Sao_Paulo')::date),
  3, 'as reservas dos dois agentes somam no mesmo contador do chip');
select extensions.is(pg_temp.reserve(3), false,
  'o vínculo do B2B (limite 3) já vê o que o MEI usou no chip');
select extensions.ok(
  (select not (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 3
     from (select public.eva_reserve_device_send_capacity('c7300000-0000-4000-8000-0000000000d1', 200) as v) r),
  'teto por chip: o MEI (vínculo 200) também para no teto comum do chip (3)');
select extensions.is(private.eva_chips_venda_device_daily_limit('c7300000-0000-4000-8000-0000000000d4', 200), 200,
  'chip sem vínculo de prospecção: o helper devolve o limite pedido');
select extensions.ok(
  not has_function_privilege('anon', 'private.eva_chips_venda_device_daily_limit(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('authenticated', 'private.eva_chips_venda_device_daily_limit(uuid,integer)', 'EXECUTE')
  and not has_function_privilege('service_role', 'private.eva_chips_venda_device_daily_limit(uuid,integer)', 'EXECUTE'),
  'o helper do teto por chip não tem EXECUTE para as roles de API');

-- Flag desligada: volta o limite do vínculo de quem reserva, exatamente como antes.
update private.eva_feature_flag_overrides set enabled = false
 where empresa_id = 'c7100000-0000-4000-8000-000000000001' and flag_key = 'eva.chips_venda_compartilhados';
select extensions.is(private.eva_chips_venda_device_daily_limit('c7300000-0000-4000-8000-0000000000d1', 200), 200,
  'flag desligada: o helper devolve o limite pedido');
select extensions.ok(
  (select (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 200 and (r.v->>'sentCount')::integer = 4
     from (select public.eva_reserve_device_send_capacity('c7300000-0000-4000-8000-0000000000d1', 200) as v) r),
  'flag desligada: o MEI reserva pelo limite do próprio vínculo (200), como hoje');
update private.eva_feature_flag_overrides set enabled = true
 where empresa_id = 'c7100000-0000-4000-8000-000000000001' and flag_key = 'eva.chips_venda_compartilhados';

-- Com a rampa por chip ligada, o teto do dia do chip é least(teto dos vínculos, patamar da rampa),
-- o mesmo para todos os agentes do chip.
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled, config)
values ('c7100000-0000-4000-8000-000000000001', 'eva.daily_dispatch_ramp', true,
  '{"perChip": {"coldStepsEnabled": true}}'::jsonb)
on conflict (empresa_id, flag_key) do update set enabled = true, config = excluded.config;
update public.agent_devices set daily_limit = 200
 where agent_id = 'c7400000-0000-4000-8000-0000000000a2' and device_id = 'c7300000-0000-4000-8000-0000000000d1';
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true); -- act_as gravou claim.role, que auth.role() lê primeiro
select extensions.ok(
  (select (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 50 and (r.v->>'sentCount')::integer = 5
     from (select public.eva_reserve_device_send_capacity('c7300000-0000-4000-8000-0000000000d1', 200) as v) r),
  'rampa ligada: chip sem dia anterior fica no patamar 50, para os dois agentes');
reset role;
set local session_replication_role = replica;
update public.device_daily_usage set sent_count = 50
 where device_id = 'c7300000-0000-4000-8000-0000000000d1'
   and day = (now() at time zone 'America/Sao_Paulo')::date;
set local session_replication_role = origin;
set local role service_role;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select set_config('request.jwt.claim.role', 'service_role', true); -- act_as gravou claim.role, que auth.role() lê primeiro
select extensions.ok(
  (select not (r.v->>'reserved')::boolean and (r.v->>'limit')::integer = 50
      and r.v->>'reason' = 'daily_ramp_chip_capacity_exhausted'
     from (select public.eva_reserve_device_send_capacity('c7300000-0000-4000-8000-0000000000d1', 200) as v) r),
  'rampa ligada: patamar 50 esgotado no chip, nenhum agente passa');
reset role;
update public.agent_devices set daily_limit = 3
 where agent_id = 'c7400000-0000-4000-8000-0000000000a2' and device_id = 'c7300000-0000-4000-8000-0000000000d1';
delete from private.eva_feature_flag_overrides
 where empresa_id = 'c7100000-0000-4000-8000-000000000001' and flag_key = 'eva.daily_dispatch_ramp';
select pg_temp.act_as('c7000000-0000-4000-8000-0000000000c1');

-- ── 4. Resposta do lead volta ao agente da campanha certa ────────────────────────────────
insert into public.blast_campaigns(id, agent_id, user_id, name, status, total_contacts, interval_seconds,
  approval_status, send_window_start, send_window_end, send_weekdays, send_timezone, empresa_id, channel) values
  ('c7500000-0000-4000-8000-0000000000c1', 'c7400000-0000-4000-8000-0000000000a1', 'c7000000-0000-4000-8000-0000000000c1',
   'Campanha MEI', 'pending', 2, 5, 'approved', time '00:00:00', time '23:59:59.999999',
   array[1,2,3,4,5,6,7]::smallint[], 'UTC', 'c7100000-0000-4000-8000-000000000001', 'whatsapp'),
  ('c7500000-0000-4000-8000-0000000000c2', 'c7400000-0000-4000-8000-0000000000a2', 'c7000000-0000-4000-8000-0000000000c1',
   'Campanha B2B', 'pending', 1, 5, 'approved', time '00:00:00', time '23:59:59.999999',
   array[1,2,3,4,5,6,7]::smallint[], 'UTC', 'c7100000-0000-4000-8000-000000000001', 'whatsapp');
insert into public.blast_contacts(id, campaign_id, phone, status, sent_device_id, sent_at) values
  ('c7600000-0000-4000-8000-000000000001', 'c7500000-0000-4000-8000-0000000000c1', '5541988780001', 'sent',
   'c7300000-0000-4000-8000-0000000000d1', now()),
  ('c7600000-0000-4000-8000-000000000002', 'c7500000-0000-4000-8000-0000000000c1', '5541988780002', 'pending', null, null),
  ('c7600000-0000-4000-8000-000000000003', 'c7500000-0000-4000-8000-0000000000c2', '5541988780003', 'sent',
   'c7300000-0000-4000-8000-0000000000d1', now());
insert into private.eva_whatsapp_agent_reply_scopes(empresa_id, device_id, agent_id, route_kind, campaign_id,
  active, expires_at, max_attempts, reason) values
  ('c7100000-0000-4000-8000-000000000001', 'c7300000-0000-4000-8000-0000000000d1', 'c7400000-0000-4000-8000-0000000000a1',
   'campaign_reply', 'c7500000-0000-4000-8000-0000000000c1', true, now() + interval '1 day', 10, 'Escopo sintético MEI'),
  ('c7100000-0000-4000-8000-000000000001', 'c7300000-0000-4000-8000-0000000000d1', 'c7400000-0000-4000-8000-0000000000a2',
   'campaign_reply', 'c7500000-0000-4000-8000-0000000000c2', true, now() + interval '1 day', 10, 'Escopo sintético B2B');

select extensions.is(
  (select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
     from public.resolve_inbound_route('c7300000-0000-4000-8000-0000000000d1', '5541988780001')),
  jsonb_build_object('agent_id', 'c7400000-0000-4000-8000-0000000000a1'::uuid, 'reason', 'blast', 'conflict', false),
  'lead da campanha MEI responde no chip compartilhado e volta ao agente MEI');
select extensions.is(
  (select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
     from public.resolve_inbound_route('c7300000-0000-4000-8000-0000000000d1', '5541988780003')),
  jsonb_build_object('agent_id', 'c7400000-0000-4000-8000-0000000000a2'::uuid, 'reason', 'blast', 'conflict', false),
  'lead da campanha B2B responde no mesmo chip e volta ao agente B2B');
insert into public.conversations(id, agent_id, device_id, contact_number, status, empresa_id) values
  ('c7700000-0000-4000-8000-000000000001', 'c7400000-0000-4000-8000-0000000000a2',
   'c7300000-0000-4000-8000-0000000000d1', '5541988780009', 'active', 'c7100000-0000-4000-8000-000000000001');
select extensions.is(
  (select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
     from public.resolve_inbound_route('c7300000-0000-4000-8000-0000000000d1', '5541988780009')),
  jsonb_build_object('agent_id', 'c7400000-0000-4000-8000-0000000000a2'::uuid, 'reason', 'conversation', 'conflict', false),
  'a conversa manda: quem abriu continua, mesmo com outro agente de prospecção no chip');
select extensions.is(
  (select jsonb_build_object('agent_id', agent_id, 'reason', route_reason, 'conflict', routing_conflict)
     from public.resolve_inbound_route('c7300000-0000-4000-8000-0000000000d1', '5541988780099')),
  jsonb_build_object('agent_id', 'c7400000-0000-4000-8000-0000000000a3'::uuid,
    'reason', 'spontaneous_receptive_product_fallback', 'conflict', false),
  'número sem campanha vai ao receptivo único: sem conflito e sem "Sem atendente"');

-- ── 5. Sync do grupo de chips com os agentes de venda ────────────────────────────────────
select pg_temp.act_as('c7000000-0000-4000-8000-000000000002');
select pg_temp.expect_error(
  $q$select public.eva_sales_chip_pool_sync('c7100000-0000-4000-8000-000000000001',
    'sync-chips-venda-0002', 'Vendedor tenta ligar os chips')$q$,
  'restricted to the active');
select pg_temp.act_as('c7000000-0000-4000-8000-0000000000c1');
create temporary table receipts(label text primary key, body jsonb);
insert into receipts select 'sync', public.eva_sales_chip_pool_sync('c7100000-0000-4000-8000-000000000001',
  'sync-chips-venda-0003', 'Dono liga os chips de venda');
select extensions.is((select (body->>'addedCount')::integer from receipts where label = 'sync'), 2,
  'o chip novo do grupo vai para os dois agentes de venda (o compartilhado já tinha os dois)');
select extensions.is(
  (select array_agg(b.agent_id order by b.agent_id) from public.agent_devices b
    where b.device_id = 'c7300000-0000-4000-8000-0000000000d4' and b.lifecycle = 'active'),
  array['c7400000-0000-4000-8000-0000000000a1', 'c7400000-0000-4000-8000-0000000000a2']::uuid[],
  'MEI e B2B passam a disparar pelo chip novo');
select extensions.is(
  (select jsonb_agg(s order by s->>'deviceId') from receipts r, jsonb_array_elements(r.body->'skippedChips') s
    where r.label = 'sync'),
  jsonb_build_array(
    jsonb_build_object('deviceId', 'c7300000-0000-4000-8000-0000000000d2', 'reason', 'otp'),
    jsonb_build_object('deviceId', 'c7300000-0000-4000-8000-0000000000d3', 'reason', 'receptive_only')),
  'chip de OTP e chip só de recebimento ficam de fora');
select extensions.is(
  (select count(*)::integer from public.agent_devices b join public.agents a on a.id = b.agent_id
    where b.device_id in ('c7300000-0000-4000-8000-0000000000d2', 'c7300000-0000-4000-8000-0000000000d3',
                          'c7300000-0000-4000-8000-0000000000d5')
      and a.type = 'prospecting'),
  0, 'nenhum agente de venda entra em chip de OTP, de recebimento ou em quarentena');
insert into receipts select 'sync-replay', public.eva_sales_chip_pool_sync('c7100000-0000-4000-8000-000000000001',
  'sync-chips-venda-0003', 'Dono liga os chips de venda');
select extensions.ok((select (body->>'replayed')::boolean from receipts where label = 'sync-replay'),
  'a mesma chave devolve o mesmo resultado sem repetir');

-- ── 6. Escopo campaign_reply da campanha em todos os chips dela ──────────────────────────
insert into private.eva_external_effect_controls(effect, mode, global_allowed)
values ('whatsapp_agent_reply', 'allowlist', false)
on conflict (effect) do update set mode = excluded.mode, global_allowed = excluded.global_allowed;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason) values
  ('whatsapp_agent_reply', 'c7100000-0000-4000-8000-000000000001', 'Synthetic shared chips approval')
on conflict do nothing;

select pg_temp.act_as('c7000000-0000-4000-8000-000000000002');
select pg_temp.expect_error(
  $q$select public.eva_whatsapp_campaign_reply_authorize_all_devices('c7100000-0000-4000-8000-000000000001',
    'c7500000-0000-4000-8000-0000000000c1', now() + interval '2 days', 20, 'reply-all-chips-0001',
    'Vendedor tenta autorizar')$q$,
  'whatsapp_scope_admin_c_level_required');
select pg_temp.act_as('c7000000-0000-4000-8000-0000000000c1');
select pg_temp.expect_error(
  $q$select public.eva_whatsapp_campaign_reply_authorize_all_devices('c7100000-0000-4000-8000-000000000001',
    'c7500000-0000-4000-8000-0000000000c1', now() + interval '8 days', 20, 'reply-all-chips-0002',
    'Dono autoriza por tempo demais')$q$,
  'whatsapp_campaign_reply_invalid_expiration');
insert into receipts select 'all', public.eva_whatsapp_campaign_reply_authorize_all_devices(
  'c7100000-0000-4000-8000-000000000001', 'c7500000-0000-4000-8000-0000000000c1',
  now() + interval '2 days', 20, 'reply-all-chips-0003', 'Dono autoriza a campanha MEI em todos os chips');
select extensions.is(
  (select array_agg(s->>'deviceId' order by s->>'deviceId') from receipts r, jsonb_array_elements(r.body->'scopes') s
    where r.label = 'all'),
  array['c7300000-0000-4000-8000-0000000000d1', 'c7300000-0000-4000-8000-0000000000d4'],
  'o escopo da campanha MEI é autorizado nos dois chips do agente');
select extensions.is(
  (select count(*)::integer from private.eva_whatsapp_agent_reply_scopes
    where campaign_id = 'c7500000-0000-4000-8000-0000000000c1' and route_kind = 'campaign_reply' and active),
  2, 'o escopo vivo anterior do chip compartilhado foi substituído, não duplicado');
select extensions.is(
  (select approved_contact_ids from private.eva_whatsapp_agent_reply_scopes
    where campaign_id = 'c7500000-0000-4000-8000-0000000000c1' and active
      and device_id = 'c7300000-0000-4000-8000-0000000000d4'),
  array['c7600000-0000-4000-8000-000000000002']::uuid[],
  'no chip novo só entram os contatos ainda não enviados (os enviados por outro chip ficam de fora)');
select extensions.is(
  (select count(*)::integer from private.eva_whatsapp_agent_reply_scopes
    where campaign_id = 'c7500000-0000-4000-8000-0000000000c2' and active),
  1, 'a campanha B2B no mesmo chip não é tocada');

select * from extensions.finish();
rollback;
