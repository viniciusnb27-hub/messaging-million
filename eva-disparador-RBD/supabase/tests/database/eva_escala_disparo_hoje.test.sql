-- Escala S6 (28/10): painel "Hoje" do disparo. Dado sintético, volta no rollback; nenhum
-- provedor, mensagem ou efeito externo é tocado.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('e8280600-0000-4000-8000-000000000001', 's6-reader@example.invalid'),
  ('e8280600-0000-4000-8000-000000000002', 's6-outsider@example.invalid');
insert into public.profiles(id, active) values
  ('e8280600-0000-4000-8000-000000000001', true),
  ('e8280600-0000-4000-8000-000000000002', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug) values
  ('e8280600-0000-4000-8000-000000000010', 'S6 fixture', 's6-fixture'),
  ('e8280600-0000-4000-8000-000000000011', 'S6 outra', 's6-outra');
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('e8280600-0000-4000-8000-000000000010', 'e8280600-0000-4000-8000-000000000001', 'admin', true),
  ('e8280600-0000-4000-8000-000000000011', 'e8280600-0000-4000-8000-000000000002', 'admin', true);
insert into private.eva_user_capability_overrides(empresa_id, user_id, capability, effect, reason) values
  ('e8280600-0000-4000-8000-000000000010', 'e8280600-0000-4000-8000-000000000001', 'integrations.read', 'grant', 'Synthetic S6 reader');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('e8280600-0000-4000-8000-000000000030', 'e8280600-0000-4000-8000-000000000001',
   'e8280600-0000-4000-8000-000000000010', 'S6 prospecting', 'prospecting', 'active');
insert into public.blast_campaigns(id, user_id, empresa_id, agent_id, name, status, channel, interval_seconds)
values ('e8280600-0000-4000-8000-000000000101', 'e8280600-0000-4000-8000-000000000001',
  'e8280600-0000-4000-8000-000000000010', 'e8280600-0000-4000-8000-000000000030', 'S6 paused', 'paused', 'whatsapp', 90);

-- 60 envios hoje (1 com resposta), 1 pendente e 1 enviado há 2 dias, que não contam.
insert into public.blast_contacts(campaign_id, phone, status, sent_at)
select 'e8280600-0000-4000-8000-000000000101', '554198810' || lpad(n::text, 4, '0'),
  case when n = 1 then 'replied' else 'sent' end::public.contact_status, now()
from generate_series(1, 60) n;
insert into public.blast_contacts(campaign_id, phone, status, sent_at) values
  ('e8280600-0000-4000-8000-000000000101', '5541988109001', 'pending', null),
  ('e8280600-0000-4000-8000-000000000101', '5541988109002', 'sent', now() - interval '2 days');
-- 3 pediram para sair hoje (5%), 1 antigo.
insert into public.crm_contact_suppressions(empresa_id, channel, reason, source, destination_hash, created_at) values
  ('e8280600-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test', private.eva_whatsapp_destination_hash('5541988100001'), now()),
  ('e8280600-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test', private.eva_whatsapp_destination_hash('5541988100002'), now()),
  ('e8280600-0000-4000-8000-000000000010', 'all', 'Pediu para sair', 'test', private.eva_whatsapp_destination_hash('5541988100003'), now()),
  ('e8280600-0000-4000-8000-000000000010', 'whatsapp', 'Pediu para sair', 'test', private.eva_whatsapp_destination_hash('5541988100004'), now() - interval '3 days');

-- Chips: A ativo, B pausado (circuito aberto), C bloqueado (erro), D aquecendo.
insert into public.devices(id, user_id, name, instance_name, status, provider, circuit_open_until) values
  ('e8280600-0000-4000-8000-000000000a01', 'e8280600-0000-4000-8000-000000000001', 'Chip A', 's6-a', 'connected', 'uazapi', null),
  ('e8280600-0000-4000-8000-000000000a02', 'e8280600-0000-4000-8000-000000000001', 'Chip B', 's6-b', 'connected', 'uazapi', now() + interval '1 hour'),
  ('e8280600-0000-4000-8000-000000000a03', 'e8280600-0000-4000-8000-000000000001', 'Chip C', 's6-c', 'error', 'uazapi', null),
  ('e8280600-0000-4000-8000-000000000a04', 'e8280600-0000-4000-8000-000000000001', 'Chip D', 's6-d', 'connected', 'uazapi', null);
insert into public.device_empresa_assignments(device_id, empresa_id)
select id, 'e8280600-0000-4000-8000-000000000010' from public.devices where id::text like 'e8280600-0000-4000-8000-000000000a0%';
insert into private.eva_chip_pool_members(device_id, empresa_id, stage) values
  ('e8280600-0000-4000-8000-000000000a04', 'e8280600-0000-4000-8000-000000000010', 'aquecimento');

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
  select set_config('request.jwt.claim.sub', p_user::text, true);
  select set_config('request.jwt.claim.role', 'authenticated', true);
$$;
create function pg_temp.expect_error(p_sql text, p_message text) returns text language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    if sqlerrm not like '%' || p_message || '%' then raise; end if;
    return extensions.pass('Denied: ' || p_message);
  end;
  raise exception 'Expected denial did not occur: %', p_message;
end; $$;

select ok(not has_function_privilege('anon', 'public.eva_disparo_hoje(uuid,numeric,numeric)', 'EXECUTE'), 'anon não lê o painel');
select ok(has_function_privilege('authenticated', 'public.eva_disparo_hoje(uuid,numeric,numeric)', 'EXECUTE'), 'a tela alcança o painel');

-- Quem não é da empresa não lê; limite fora da faixa é recusado.
select pg_temp.act_as('e8280600-0000-4000-8000-000000000002');
select pg_temp.expect_error($q$select public.eva_disparo_hoje('e8280600-0000-4000-8000-000000000010')$q$, 'eva_disparo_hoje_forbidden');
select pg_temp.act_as('e8280600-0000-4000-8000-000000000001');
select pg_temp.expect_error($q$select public.eva_disparo_hoje('e8280600-0000-4000-8000-000000000011')$q$, 'eva_disparo_hoje_forbidden');
select pg_temp.expect_error($q$select public.eva_disparo_hoje('e8280600-0000-4000-8000-000000000010', 150, 10)$q$, 'eva_disparo_hoje_forbidden');

create temp table s6_hoje as
  select public.eva_disparo_hoje('e8280600-0000-4000-8000-000000000010') as j;

select extensions.is((select (j->>'sent')::int from s6_hoje), 60, 'conta só os envios de hoje');
select extensions.is((select (j->>'replies')::int from s6_hoje), 1, 'conta quem respondeu');
select extensions.is((select (j->'optOuts'->>'count')::int from s6_hoje), 3, 'conta os SAIR de hoje, sem o antigo');
select extensions.is((select (j->'optOuts'->>'pct')::numeric from s6_hoje), 5.0, 'taxa de SAIR sobre os envios');
select extensions.is((select (j->'chips'->>'active')::int from s6_hoje), 1, 'um chip ativo');
select extensions.is((select (j->'chips'->>'paused')::int from s6_hoje), 1, 'um chip pausado');
select extensions.is((select (j->'chips'->>'blocked')::int from s6_hoje), 1, 'um chip bloqueado');
select extensions.is((select (j->'chips'->>'warming')::int from s6_hoje), 1, 'um chip aquecendo, fora da taxa');
select extensions.is((select (j->'chips'->>'total')::int from s6_hoje), 4, 'total de chips da empresa');
select extensions.is((select (j->'blockRate'->>'pct')::numeric from s6_hoje), 66.7, 'bloqueio = pausados e bloqueados sobre os que disparam');
select extensions.is((select (j->>'goal')::int from s6_hoje),
  (private.eva_chip_pool_capacity('e8280600-0000-4000-8000-000000000a01') -> 'caps' ->> 'blast')::int,
  'meta do dia = cota de disparo do chip ativo');
select ok((select (j->>'goal')::int from s6_hoje) > 0, 'a meta é maior que zero');
select extensions.is((select jsonb_path_exists(j, '$.alerts[*] ? (@.code == "sair_alto")') from s6_hoje), true, 'alerta de SAIR acima do limite');
select extensions.is((select jsonb_path_exists(j, '$.alerts[*] ? (@.code == "bloqueio_alto")') from s6_hoje), true, 'alerta de bloqueio acima do limite');
select extensions.is((select (j->'payments'->>'count')::int from s6_hoje), 0, 'sem pagamento hoje');
select extensions.is((select (j->'proposals'->>'sent')::int from s6_hoje), 0, 'sem proposta hoje');
select ok((select (j ? 'aiCost') and (j ? 'conversations') and (j ? 'generatedAt') from s6_hoje), 'o painel traz custo de IA, conversas e hora');

-- Limites folgados apagam os alertas de taxa.
select extensions.is(
  (select jsonb_array_length(public.eva_disparo_hoje('e8280600-0000-4000-8000-000000000010', 10, 90) -> 'alerts')),
  0, 'sem alerta quando os limites não são passados');

select * from extensions.finish();
rollback;
