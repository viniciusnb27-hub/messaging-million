-- 20261110900000: motivo transacional pedido_mobipedidos, confirmação de SAIR no banco e teto da IA.
-- Fixtures sintéticas, tudo em rollback. Nunca contra projeto remoto.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c8000000-0000-4000-8000-000000000001', 'faixa-pedido-dono@example.invalid')
on conflict (id) do nothing;

set local session_replication_role = replica;
insert into public.crm_empresas(id, name, slug, active) values
  ('c8100000-0000-4000-8000-000000000001', 'Faixa pedido empresa', 'faixa-pedido-empresa', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('c8100000-0000-4000-8000-000000000001', 'c8000000-0000-4000-8000-000000000001', 'operator', true);
insert into public.devices(id, user_id, name, instance_name, provider, status) values
  ('c8300000-0000-4000-8000-000000000001', 'c8000000-0000-4000-8000-000000000001',
   'Chip da loja', 'faixapedidoloja', 'uazapi', 'connected'),
  ('c8300000-0000-4000-8000-000000000002', 'c8000000-0000-4000-8000-000000000001',
   'Chip sem loja', 'faixapedidosolto', 'uazapi', 'connected');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c8300000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001'),
  ('c8300000-0000-4000-8000-000000000002', 'c8100000-0000-4000-8000-000000000001');
insert into pedidos.tenants (id, name, slug) values
  ('c8400000-0000-4000-8000-000000000001', 'Faixa Tenant', 'faixa-tenant');
insert into pedidos.restaurants (id, tenant_id, name, slug) values
  ('c8500000-0000-4000-8000-000000000001', 'c8400000-0000-4000-8000-000000000001', 'Faixa Loja', 'faixa-loja');
insert into pedidos.whatsapp_connections (restaurant_id, empresa_id, device_id, status)
values ('c8500000-0000-4000-8000-000000000001', 'c8100000-0000-4000-8000-000000000001',
  'c8300000-0000-4000-8000-000000000001', 'connected');
set local session_replication_role = origin;

update private.eva_external_effect_controls set mode = 'allowlist', global_allowed = false
 where effect = 'whatsapp';
update private.eva_whatsapp_global_dispatch_policy set enabled = false where singleton;
insert into private.eva_external_effect_empresa_allowlist(effect, empresa_id, reason)
values ('whatsapp', 'c8100000-0000-4000-8000-000000000001', 'teste faixa pedido')
on conflict do nothing;
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('c8100000-0000-4000-8000-000000000001', 'eva.whatsapp_transacional', true);

create function pg_temp.at(p_day integer, p_time time) returns timestamptz language sql stable as $$
  select (((now() at time zone 'America/Sao_Paulo')::date + p_day) + p_time)
    at time zone 'America/Sao_Paulo'
$$;

create function pg_temp.tx(p_destination text, p_reason text default 'pedido_mobipedidos',
  p_outbox uuid default null, p_at timestamptz default null,
  p_device uuid default 'c8300000-0000-4000-8000-000000000001')
returns text language sql as $$
  select private.eva_whatsapp_transactional_decide(
    p_device, p_destination, p_reason, 'sistema', p_outbox,
    coalesce(p_at, pg_temp.at(1, '23:30')))->>'code'
$$;

-- ── Motivo novo ──────────────────────────────────────────────────────────────────────────
select is(pg_temp.tx('5581988880001'), 'destination_not_in_test_list',
  'modo de teste (padrão) continua valendo para o motivo novo');
select ok(private.eva_whatsapp_transactional_test_destination_add(
  'c8100000-0000-4000-8000-000000000001', '5581988880001', interval '7 days', 'teste') is not null,
  'número de teste entra na allowlist');
select is(pg_temp.tx('5581988880001'), 'allowed',
  'sem conversa na EVA e às 23h30: o aviso de pedido é liberado (sem validação nem janela)');
select is(pg_temp.tx('5581988880001', p_at => pg_temp.at(1, '03:00')), 'allowed',
  'madrugada também (sem janela de horário)');
select is(pg_temp.tx('5581988880001', 'flow_crm'), 'destination_whatsapp_not_validated',
  'os outros motivos continuam exigindo WhatsApp validado');
select is(pg_temp.tx('5581988880001', p_device => 'c8300000-0000-4000-8000-000000000002'),
  'pedido_device_not_store', 'o motivo só vale em chip com conexão de loja');
select is(pg_temp.tx('5581988880001', 'promocao'), 'reason_not_allowed', 'motivo fora da lista barra');

insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash)
values ('c8100000-0000-4000-8000-000000000001', 'whatsapp', 'Pediu para sair', 'pgtap',
  private.eva_whatsapp_destination_hash('5581988880002'));
select ok(private.eva_whatsapp_transactional_test_destination_add(
  'c8100000-0000-4000-8000-000000000001', '5581988880002', interval '7 days', 'teste 2') is not null,
  'segundo número de teste');
select is(pg_temp.tx('5581988880002'), 'destination_opted_out',
  'supressão (crm_contact_suppressions) continua barrando o motivo novo');

update private.eva_external_effect_controls set mode = 'disabled' where effect = 'whatsapp';
select is(pg_temp.tx('5581988880001'), 'external_effect_disabled', 'efeito externo desligado barra');
update private.eva_external_effect_controls set mode = 'allowlist' where effect = 'whatsapp';

-- ── Limites próprios (padrão 60 por contato; configurável por empresa) ───────────────────
select is((select column_default from information_schema.columns
            where table_schema = 'private' and table_name = 'eva_whatsapp_transactional_settings'
              and column_name = 'max_per_contact_day_pedidos'), '60', 'padrão: 60 por contato por dia');
insert into private.eva_whatsapp_transactional_settings
  (empresa_id, test_mode, max_per_contact_day_pedidos, max_per_chip_day_pedidos)
values ('c8100000-0000-4000-8000-000000000001', false, 4, 5);
select is(pg_temp.tx('5581988880003', p_outbox => 'c8600000-0000-4000-8000-000000000001'), 'reserved', '1º aviso');
select is(pg_temp.tx('5581988880003', p_outbox => 'c8600000-0000-4000-8000-000000000002'), 'reserved', '2º aviso');
select is(pg_temp.tx('5581988880003', p_outbox => 'c8600000-0000-4000-8000-000000000003'), 'reserved', '3º aviso');
select is(pg_temp.tx('5581988880003', p_outbox => 'c8600000-0000-4000-8000-000000000004'), 'reserved',
  '4º aviso: muito além dos 2 dos outros motivos');
select is(pg_temp.tx('5581988880003', p_outbox => 'c8600000-0000-4000-8000-000000000005'),
  'contact_daily_limit', '5º: limite por contato configurado (4)');
select is(pg_temp.tx('5581988880004', p_outbox => 'c8600000-0000-4000-8000-000000000006'), 'reserved',
  'outro contato usa o 5º do chip');
select is(pg_temp.tx('5581988880005', p_outbox => 'c8600000-0000-4000-8000-000000000007'),
  'chip_daily_limit', 'limite do chip próprio do motivo (5)');
select is((select count(*)::int from private.eva_whatsapp_transactional_log
            where reason = 'pedido_mobipedidos'), 5, 'registro guarda o motivo novo');
select is(pg_temp.tx('5581988880003', 'flow_crm', 'c8600000-0000-4000-8000-000000000008'),
  'destination_whatsapp_not_validated', 'envios do motivo novo não ocupam a cota dos outros');

-- ── SAIR: dedup por mensagem e 1 confirmação por 24 h ────────────────────────────────────
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880010', 'MSG-1'), true, '1ª confirmação');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880010', 'MSG-1'), false, 'mesma mensagem: não repete');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880010', 'MSG-2'), false,
  'outra mensagem do mesmo contato dentro de 24 h: não repete');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880011', 'MSG-3'), true, 'outro contato confirma');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880011', null), false, 'sem id: ainda vale 1 por 24 h');
update pedidos_private.whatsapp_optout_confirms
   set confirmed_at = now() - interval '25 hours', purge_after = now() - interval '1 hour';
update pedidos_private.whatsapp_optout_messages
   set created_at = now() - interval '25 hours', purge_after = now() - interval '1 hour';
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', '+5581988880010', 'MSG-4'), true,
  'passadas 24 h o contato volta a poder confirmar');
select is((select count(*)::int from pedidos_private.whatsapp_optout_messages where purge_after <= now()), 0,
  'registros vencidos foram apagados pela própria RPC');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000002', '+5581988880012', 'MSG-5'), false, 'device sem loja: false');
select is(pedidos.whatsapp_optout_confirm_claim(
  'c8300000-0000-4000-8000-000000000001', 'abc', 'MSG-6'), false, 'telefone inválido: false');
select ok(has_function_privilege('service_role', 'pedidos.whatsapp_optout_confirm_claim(uuid,text,text)', 'EXECUTE'),
  'service_role executa');
select ok(not has_function_privilege('anon', 'pedidos.whatsapp_optout_confirm_claim(uuid,text,text)', 'EXECUTE'),
  'anon não executa');
select ok(not has_function_privilege('authenticated', 'pedidos.whatsapp_optout_confirm_claim(uuid,text,text)', 'EXECUTE'),
  'authenticated não executa');
select ok((select relrowsecurity from pg_class where oid = 'pedidos_private.whatsapp_optout_confirms'::regclass),
  'confirmações com RLS');
select ok((select relrowsecurity from pg_class where oid = 'pedidos_private.whatsapp_optout_messages'::regclass),
  'mensagens com RLS');

-- ── Teto da IA vem do banco ──────────────────────────────────────────────────────────────
select is(pedidos_private.mobipedidos_ai_fair_use_limit(), 1000, 'fonte única do uso justo');
select ok((select prosrc from pg_proc where oid = 'pedidos.ai_context_for_device(uuid,text)'::regprocedure)
  like '%fair_use_limit%', 'ai_context_for_device.usage expõe fair_use_limit');
select ok((select prosrc from pg_proc where oid = 'pedidos_private.mobipedidos_ai_settings_view(uuid)'::regprocedure)
  like '%mobipedidos_ai_fair_use_limit()%', 'a tela lê do mesmo lugar');
select ok(has_function_privilege('service_role', 'pedidos.ai_context_for_device(uuid,text)', 'EXECUTE'),
  'grant do contexto da IA mantido');

select * from finish();
rollback;
