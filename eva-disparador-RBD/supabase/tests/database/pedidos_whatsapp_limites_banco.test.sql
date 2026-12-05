-- 20261112200000: limites da IA e da faixa do pedido contados no banco (2ª rodada de segurança, com a ressalva da revisão).
-- Fixtures sintéticas, tudo em rollback. Nunca contra projeto remoto.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c9000000-0000-4000-8000-000000000001', 'limites-banco-dono@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('c9100000-0000-4000-8000-000000000001', 'Limites banco empresa', 'limites-banco-empresa', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c9100000-0000-4000-8000-000000000001', 'c9000000-0000-4000-8000-000000000001', 'operator', true);
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('c9300000-0000-4000-8000-000000000001', 'c9000000-0000-4000-8000-000000000001',
   'Chip da loja', 'limitesbancoloja', 'uazapi', 'connected'),
  ('c9300000-0000-4000-8000-000000000002', 'c9000000-0000-4000-8000-000000000001',
   'Chip sem loja', 'limitesbancosolto', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c9300000-0000-4000-8000-000000000001', 'c9100000-0000-4000-8000-000000000001'),
  ('c9300000-0000-4000-8000-000000000002', 'c9100000-0000-4000-8000-000000000001');
insert into pedidos.tenants (id, name, slug) values
  ('c9400000-0000-4000-8000-000000000001', 'Limites Tenant', 'limites-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c9500000-0000-4000-8000-000000000001', 'c9400000-0000-4000-8000-000000000001', 'Limites Loja', 'limites-loja');
insert into pedidos.whatsapp_connections (restaurant_id, empresa_id, device_id, status)
values ('c9500000-0000-4000-8000-000000000001', 'c9100000-0000-4000-8000-000000000001',
  'c9300000-0000-4000-8000-000000000001', 'connected');
set local session_replication_role = origin;

-- ── 1. Limite por contato da IA (atômico, no banco) ──────────────────────────────────────
select is(pedidos_private.mobipedidos_ai_contact_hourly_limit(), 30, 'teto por contato/hora: fonte única');

create function pg_temp.hit(p_phone text default '+5581977770001',
  p_device uuid default 'c9300000-0000-4000-8000-000000000001')
returns jsonb language sql as $$ select pedidos.ai_contact_rate_hit(p_device, p_phone) $$;
create function pg_temp.h(p_phone text) returns text language sql as $$
  select private.eva_whatsapp_destination_hash(p_phone) $$;

select is((select count(*)::int from generate_series(1, 30) g
            where (pg_temp.hit())->>'allowed' = 'true'), 30, '30 mensagens na hora passam');
select is(pg_temp.hit(), jsonb_build_object('allowed', false, 'notify', true, 'hits', 31, 'limit', 30),
  '31ª: bloqueada, com aviso único');
select is(pg_temp.hit()->>'notify', 'false', '32ª: bloqueada e sem novo aviso');
select is(pg_temp.hit('+5581977770009')->>'allowed', 'true', 'outro contato tem a própria contagem');
select is((select hits from pedidos_private.ai_contact_rate where destination_hash = pg_temp.h('+5581977770001')), 32,
  'a contagem está numa linha só por contato (upsert)');
select is((select count(*)::int from information_schema.columns
            where table_schema = 'pedidos_private' and table_name = 'ai_contact_rate'
              and column_name = 'phone_e164'), 0, 'sem telefone em claro na tabela');
select is((select count(*)::int from pedidos_private.ai_contact_rate
            where destination_hash !~ '^[0-9a-f]{64}$'), 0, 'só hash do destino');
update pedidos_private.ai_contact_rate set window_start = now() - interval '61 minutes'
 where destination_hash = pg_temp.h('+5581977770001');
select is(pg_temp.hit(), jsonb_build_object('allowed', true, 'notify', false, 'hits', 1, 'limit', 30),
  'janela vencida: recomeça do 1');
update pedidos_private.ai_contact_rate set purge_after = now() - interval '1 minute'
 where destination_hash = pg_temp.h('+5581977770009');
select is(pg_temp.hit('+5581977770008')->>'allowed', 'true', 'outra chamada roda o purge');
select is((select count(*)::int from pedidos_private.ai_contact_rate
            where destination_hash = pg_temp.h('+5581977770009')), 0,
  'linha vencida apagada pela própria RPC');
select is(pg_temp.hit(p_device => 'c9300000-0000-4000-8000-000000000002')->>'code', 'device_not_store',
  'device sem loja: bloqueado');
select is(pg_temp.hit('abc')->>'code', 'phone_invalid', 'telefone inválido: bloqueado');
select ok((select prosrc from pg_proc where oid = 'pedidos.ai_contact_rate_hit(uuid,text)'::regprocedure)
  ~* 'for update skip locked', 'purge do limite por contato com skip locked');
select ok((select prosrc from pg_proc where oid = 'pedidos.whatsapp_inbound_touch(uuid,text)'::regprocedure)
  ~* 'for update skip locked', 'purge do registro de inbound com skip locked');

-- ── 2. Teto mensal de chamadas ao modelo (atômico, no banco) ─────────────────────────────
select is(pedidos_private.mobipedidos_ai_model_call_limit(), 20 * pedidos_private.mobipedidos_ai_fair_use_limit(),
  'teto de chamadas: função única derivada do uso justo');
select is(pedidos.ai_model_call_claim('c9500000-0000-4000-8000-000000000001')->>'allowed', 'true',
  '1ª chamada do mês liberada');
select is((select model_calls from pedidos.ai_usage_monthly
            where restaurant_id = 'c9500000-0000-4000-8000-000000000001'), 1, 'contou 1 chamada');
update pedidos.ai_usage_monthly set model_calls = pedidos_private.mobipedidos_ai_model_call_limit() - 1
 where restaurant_id = 'c9500000-0000-4000-8000-000000000001';
select is(pedidos.ai_model_call_claim('c9500000-0000-4000-8000-000000000001')->>'allowed', 'true',
  'última chamada dentro do teto liberada');
select is(pedidos.ai_model_call_claim('c9500000-0000-4000-8000-000000000001')->>'allowed', 'false',
  'acima do teto: recusada');
select is((select model_calls from pedidos.ai_usage_monthly
            where restaurant_id = 'c9500000-0000-4000-8000-000000000001'),
  pedidos_private.mobipedidos_ai_model_call_limit(), 'recusa não passa do teto');
select throws_ok($$ select pedidos.ai_model_call_claim('c9500000-0000-4000-8000-0000000000ff') $$,
  'P0001', 'MP-STORE-404-NOT_FOUND', 'loja inexistente: erro');

-- ── 3. Destino que não escreveu para a loja: avisos de no máximo 2 pedidos por dia ───────
update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'c9100000-0000-4000-8000-000000000001', 'teste limites banco')
on conflict do nothing;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c9100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true);
insert into private.eva_whatsapp_transactional_settings
  (empresa_id, test_mode, max_per_contact_day_pedidos, max_per_chip_day_pedidos)
values ('c9100000-0000-4000-8000-000000000001', false, 60, 1000);

create function pg_temp.tx(p_destination text, p_outbox uuid default gen_random_uuid())
returns text language sql as $$
  select private.eva_whatsapp_transactional_decide(
    'c9300000-0000-4000-8000-000000000001', p_destination, 'pedido_mobipedidos', 'sistema',
    p_outbox, now())->>'code'
$$;
-- Avisos sintéticos com a chave do worker (mpwa:<event_id>) e respostas do inbound
-- (pedidos-inbound:<device>:<msg>:<seq>). Gravados em modo réplica (sem FK de pedido nem gatilhos).
create temp table fx_notice (order_id uuid, kind text, outbox_id uuid) on commit drop;
create temp table fx_reply (msg text, outbox_id uuid) on commit drop;
insert into fx_notice (order_id, kind, outbox_id)
select o, k, gen_random_uuid()
  from unnest(array[
    'c9a00000-0000-4000-8000-00000000000a', 'c9a00000-0000-4000-8000-00000000000b',
    'c9a00000-0000-4000-8000-00000000000c', 'c9a00000-0000-4000-8000-0000000000e1',
    'c9a00000-0000-4000-8000-0000000000e2', 'c9a00000-0000-4000-8000-0000000000e3',
    'c9a00000-0000-4000-8000-0000000000e4', 'c9a00000-0000-4000-8000-0000000000f1']::uuid[]) o,
       unnest(array['received', 'on_the_way', 'ready_for_pickup', 'done', 'cancelled']) k;
insert into fx_reply (msg, outbox_id)
select m, gen_random_uuid() from unnest(array['SAIR-1:1', 'OI-1:1', 'SAIR-3:1', 'OI-2:1']) m;
set local session_replication_role = replica;
with ev as (select f.*, gen_random_uuid() as event_id from fx_notice f),
  n as (insert into pedidos.whatsapp_notifications (event_id, order_id, restaurant_id, kind, state)
        select ev.event_id, ev.order_id, 'c9500000-0000-4000-8000-000000000001', ev.kind, 'sending' from ev
        returning event_id)
insert into public.message_delivery_outbox (id, device_id, source, idempotency_key, content, status)
select ev.outbox_id, 'c9300000-0000-4000-8000-000000000001', 'followup', 'mpwa:' || ev.event_id::text,
  '[aviso de pedido MobiPedidos]', 'pending'
  from ev where ev.event_id in (select event_id from n);
insert into public.message_delivery_outbox (id, device_id, source, idempotency_key, content, status)
select r.outbox_id, 'c9300000-0000-4000-8000-000000000001', 'followup',
  'pedidos-inbound:c9300000-0000-4000-8000-000000000001:' || r.msg, '[resposta automática MobiPedidos]', 'pending'
  from fx_reply r;
set local session_replication_role = origin;
create function pg_temp.notice(p_order uuid, p_kind text) returns uuid language sql stable as $$
  select f.outbox_id from fx_notice f where f.order_id = p_order and f.kind = p_kind $$;
create function pg_temp.reply_outbox(p_msg text) returns uuid language sql stable as $$
  select r.outbox_id from fx_reply r where r.msg = p_msg $$;

select is((select column_default from information_schema.columns
            where table_schema = 'private' and table_name = 'eva_whatsapp_transactional_settings'
              and column_name = 'max_cold_orders_day_pedidos'), '2', 'padrão: 2 pedidos por dia sem inbound');
select throws_ok($$ update private.eva_whatsapp_transactional_settings set max_cold_orders_day_pedidos = 3
                     where empresa_id = 'c9100000-0000-4000-8000-000000000001' $$,
  '23514', null, 'a empresa não pode subir acima de 2');

-- Pedido A e pedido B de delivery (4 avisos cada): todos os 8 passam.
select is((select count(*)::int from unnest(array['received', 'on_the_way', 'ready_for_pickup', 'done']) k
            where pg_temp.tx('5581977770101',
              pg_temp.notice('c9a00000-0000-4000-8000-00000000000a', k)) = 'reserved'), 4,
  'quem não escreveu: todos os avisos do 1º pedido');
select is((select count(*)::int from unnest(array['received', 'on_the_way', 'ready_for_pickup', 'done']) k
            where pg_temp.tx('5581977770101',
              pg_temp.notice('c9a00000-0000-4000-8000-00000000000b', k)) = 'reserved'), 4,
  'quem não escreveu: todos os avisos do 2º pedido (6º aviso em diante não é cortado)');
select is(pg_temp.tx('5581977770101', pg_temp.notice('c9a00000-0000-4000-8000-00000000000c', 'received')),
  'contact_daily_limit', 'quem não escreveu: 3º pedido do dia barrado');
select is(pg_temp.tx('5581977770101', pg_temp.notice('c9a00000-0000-4000-8000-00000000000a', 'cancelled')),
  'reserved', 'novo aviso de pedido já liberado no dia passa');
select is(pg_temp.tx('5581977770101', null), 'allowed',
  'pré-checagem sem outbox não decide o limite por pedido (a reserva decide)');
select is((select count(*)::int from generate_series(1, 5) g
            where pg_temp.tx('5581977770106') = 'reserved'), 5,
  'envio frio sem pedido (falha do registro): até 5 no dia');
select is(pg_temp.tx('5581977770106'), 'contact_daily_limit', 'envio frio sem pedido: 6º barrado');

select is(pedidos.whatsapp_inbound_touch('c9300000-0000-4000-8000-000000000001', '+5581977770102'), true,
  'mensagem recebida em chip de loja fica registrada');
select is((select count(*)::int from unnest(array['c9a00000-0000-4000-8000-0000000000e1', 'c9a00000-0000-4000-8000-0000000000e2',
              'c9a00000-0000-4000-8000-0000000000e3']::uuid[]) o
            where pg_temp.tx('5581977770102', pg_temp.notice(o, 'received')) = 'reserved'), 3,
  'quem escreveu: sem limite de pedidos frios (3 pedidos passam)');
select is((select count(*)::int from generate_series(1, 4) g
            where pg_temp.tx('5581977770102') = 'reserved'), 4,
  'quem escreveu segue no limite normal de mensagens (passa de 5)');
select is((select destination_hash from pedidos_private.whatsapp_inbound_contacts limit 1) ~ '^[0-9a-f]{64}$', true,
  'registro guarda só o hash do destino');
update pedidos_private.whatsapp_inbound_contacts set last_inbound_at = now() - interval '25 hours';
select is(pg_temp.tx('5581977770102', pg_temp.notice('c9a00000-0000-4000-8000-0000000000e4', 'received')), 'contact_daily_limit',
  'inbound com mais de 24 h não vale mais: volta ao limite de 2 pedidos (já passou)');
select is(pedidos.whatsapp_inbound_touch('c9300000-0000-4000-8000-000000000002', '+5581977770103'), false,
  'device sem loja: não registra');
select is(pedidos.whatsapp_inbound_touch('c9300000-0000-4000-8000-000000000001', 'abc'), false,
  'telefone inválido: não registra');
update pedidos_private.whatsapp_inbound_contacts set purge_after = now() - interval '1 minute';
select is(pedidos.whatsapp_inbound_touch('c9300000-0000-4000-8000-000000000001', '+5581977770104'), true,
  'outro registro');
select is((select count(*)::int from pedidos_private.whatsapp_inbound_contacts), 1,
  'registros vencidos apagados pela própria RPC');

-- ── 4. SAIR da loja barra só o envio proativo; resposta a quem escreveu continua ─────────
select is(pedidos.whatsapp_inbound_touch('c9300000-0000-4000-8000-000000000001', '+5581977770105'), true,
  'contato escreveu SAIR');
select is(pedidos.whatsapp_opt_out('c9300000-0000-4000-8000-000000000001', '+5581977770105')->>'ok', 'true',
  'opt-out da loja gravado');
select is(pg_temp.tx('5581977770105', pg_temp.notice('c9a00000-0000-4000-8000-0000000000f1', 'received')), 'destination_opted_out',
  'aviso de pedido proativo depois do SAIR (corrida com o claim) é barrado, mesmo com inbound recente');
select is(pedidos.whatsapp_optout_confirm_claim('c9300000-0000-4000-8000-000000000001', '+5581977770105', 'SAIR-1'),
  true, 'claim da confirmação liberado');
select is(pg_temp.tx('5581977770105', pg_temp.reply_outbox('SAIR-1:1')), 'reserved',
  'a confirmação do SAIR passa');
select is(pg_temp.tx('5581977770105', pg_temp.reply_outbox('OI-1:1')), 'reserved',
  'depois do SAIR o contato escreve "oi": a resposta (IA ou menu) passa');
select is(pg_temp.tx('5581977770105', null), 'allowed', 'pré-checagem de quem escreveu passa (a reserva decide)');
select is(pg_temp.tx('5581977770105', pg_temp.notice('c9a00000-0000-4000-8000-0000000000f1', 'on_the_way')), 'destination_opted_out',
  'aviso proativo para esse contato continua barrado');
update pedidos_private.whatsapp_inbound_contacts set last_inbound_at = now() - interval '25 hours';
select is(pg_temp.tx('5581977770105', pg_temp.notice('c9a00000-0000-4000-8000-0000000000f1', 'ready_for_pickup')),
  'destination_opted_out', 'aviso proativo sem inbound recente continua barrado');
select is(pg_temp.tx('5581977770105', pg_temp.reply_outbox('SAIR-3:1')), 'reserved',
  'sem inbound registrado, a confirmação do SAIR ainda passa uma vez pela exceção');
select is(pg_temp.tx('5581977770105', pg_temp.reply_outbox('OI-2:1')), 'destination_opted_out',
  'exceção consumida: nova resposta sem inbound recente é barrada');
select is(pg_temp.tx('5581977770105', null), 'destination_opted_out',
  'sem inbound recente e com a exceção consumida, a pré-checagem também fecha');
select is(pedidos.whatsapp_optout_confirm_claim('c9300000-0000-4000-8000-000000000001', '+5581977770105', 'SAIR-2'),
  false, 'novo SAIR em 24 h não reabre a exceção');
update pedidos_private.whatsapp_optout_confirms set confirmed_at = now() - interval '25 hours';
select is(pedidos.whatsapp_optout_confirm_claim('c9300000-0000-4000-8000-000000000001', '+5581977770105', 'SAIR-4'),
  true, 'depois de 24 h o claim reabre');
select is((select escape_used_at from pedidos_private.whatsapp_optout_confirms
            where phone_e164 = '+5581977770105'), null, 'e zera a exceção');

-- ── 5. Privilégios e RLS ─────────────────────────────────────────────────────────────────
select ok(has_function_privilege('service_role', 'pedidos.ai_contact_rate_hit(uuid,text)', 'EXECUTE'), 'rate: service_role');
select ok(not has_function_privilege('anon', 'pedidos.ai_contact_rate_hit(uuid,text)', 'EXECUTE'), 'rate: anon não');
select ok(not has_function_privilege('authenticated', 'pedidos.ai_contact_rate_hit(uuid,text)', 'EXECUTE'), 'rate: authenticated não');
select ok(has_function_privilege('service_role', 'pedidos.ai_model_call_claim(uuid)', 'EXECUTE'), 'claim: service_role');
select ok(not has_function_privilege('anon', 'pedidos.ai_model_call_claim(uuid)', 'EXECUTE'), 'claim: anon não');
select ok(not has_function_privilege('authenticated', 'pedidos.ai_model_call_claim(uuid)', 'EXECUTE'), 'claim: authenticated não');
select ok(has_function_privilege('service_role', 'pedidos.whatsapp_inbound_touch(uuid,text)', 'EXECUTE'), 'touch: service_role');
select ok(not has_function_privilege('anon', 'pedidos.whatsapp_inbound_touch(uuid,text)', 'EXECUTE'), 'touch: anon não');
select ok(not has_function_privilege('authenticated', 'pedidos.whatsapp_inbound_touch(uuid,text)', 'EXECUTE'), 'touch: authenticated não');
select ok(not has_function_privilege('service_role', 'pedidos_private.mobipedidos_ai_model_call_limit()', 'EXECUTE'),
  'helper do teto é privado');
select ok(not has_function_privilege('service_role', 'pedidos_private.mobipedidos_ai_contact_hourly_limit()', 'EXECUTE'),
  'helper do limite por contato é privado');
select ok((select relrowsecurity from pg_class where oid = 'pedidos_private.ai_contact_rate'::regclass), 'rate com RLS');
select ok((select relrowsecurity from pg_class where oid = 'pedidos_private.whatsapp_inbound_contacts'::regclass),
  'inbound com RLS');
select ok(not has_table_privilege('authenticated', 'pedidos_private.ai_contact_rate', 'SELECT'), 'rate fechado para a API');
select ok(not has_table_privilege('authenticated', 'pedidos_private.whatsapp_inbound_contacts', 'SELECT'),
  'inbound fechado para a API');
select ok((select proconfig from pg_proc where oid = 'pedidos.ai_contact_rate_hit(uuid,text)'::regprocedure)
  @> array['search_path=""'], 'search_path vazio');

select * from finish();
rollback;
