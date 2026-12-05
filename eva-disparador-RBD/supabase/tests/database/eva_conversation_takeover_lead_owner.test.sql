-- 20261106170000: quem assume a conversa vira dono do lead sem dono. Sintético, tudo volta no
-- rollback, nenhum envio nem efeito de provedor.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

-- A é admin da empresa e dono do aparelho (é quem passa em user_can_access_device) e não está no
-- funil do lead. B é vendedor do funil.
insert into auth.users(id, email) values
  ('1b400000-0000-4000-8000-00000000000a', 'takeover-admin@example.invalid'),
  ('1b400000-0000-4000-8000-00000000000b', 'takeover-seller@example.invalid');
insert into public.profiles(id, name, active) values
  ('1b400000-0000-4000-8000-00000000000a', 'Admin A', true),
  ('1b400000-0000-4000-8000-00000000000b', 'Vendedora B', true)
on conflict (id) do update set active = true, name = excluded.name;
insert into public.user_roles(user_id, role) values
  ('1b400000-0000-4000-8000-00000000000a', 'admin'::public.app_role),
  ('1b400000-0000-4000-8000-00000000000b', 'seller'::public.app_role)
on conflict do nothing;
insert into public.crm_empresas(id, name, slug, active) values
  ('2b400000-0000-4000-8000-00000000000a', 'Takeover A', 'takeover-a', true);
insert into public.crm_empresa_members(empresa_id, user_id, role, active) values
  ('2b400000-0000-4000-8000-00000000000a', '1b400000-0000-4000-8000-00000000000a', 'admin', true),
  ('2b400000-0000-4000-8000-00000000000a', '1b400000-0000-4000-8000-00000000000b', 'seller', true);

set local session_replication_role = replica;
insert into public.devices(id, user_id, name, instance_name, status) values
  ('9b400000-0000-4000-8000-000000000001', '1b400000-0000-4000-8000-00000000000a', 'Chip takeover', 'takeover-chip', 'connected');
-- user_can_access_device exige o aparelho ativo na empresa.
insert into public.device_empresa_assignments(device_id, empresa_id, assigned_by) values
  ('9b400000-0000-4000-8000-000000000001', '2b400000-0000-4000-8000-00000000000a', '1b400000-0000-4000-8000-00000000000a');
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('5b400000-0000-4000-8000-00000000000a', '1b400000-0000-4000-8000-00000000000a', '2b400000-0000-4000-8000-00000000000a', 'Agente takeover', 'prospecting', 'active');
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, agent_paused, paused_by)
select ('6b400000-0000-4000-8000-0000000000a' || n)::uuid, '5b400000-0000-4000-8000-00000000000a',
       '9b400000-0000-4000-8000-000000000001', '2b400000-0000-4000-8000-00000000000a',
       '554192222000' || n, 'active', false, 'none'
  from generate_series(1, 9) n;
insert into public.pipelines(id, name, owner_id, position, empresa_id) values
  ('7b400000-0000-4000-8000-00000000000a', 'Funil takeover', '1b400000-0000-4000-8000-00000000000a', 0, '2b400000-0000-4000-8000-00000000000a');
insert into public.pipeline_stages(id, pipeline_id, name, position, color, empresa_id) values
  ('7c400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', 'Novo', 0, '#64748b', '2b400000-0000-4000-8000-00000000000a');
insert into public.pipeline_sellers(pipeline_id, seller_id, position, empresa_id) values
  ('7b400000-0000-4000-8000-00000000000a', '1b400000-0000-4000-8000-00000000000b', 0, '2b400000-0000-4000-8000-00000000000a');
insert into public.crm_lead_intake_queues(id, empresa_id, name, active) values
  ('3b400000-0000-4000-8000-00000000000a', '2b400000-0000-4000-8000-00000000000a', 'Fila takeover', true);
-- a4 não tem lead.
insert into public.crm_leads(id, empresa_id, pipeline_id, stage_id, contact_name, assigned_seller_id, lead_queue_id,
    lifecycle_status, conversation_id, routing_status, routing_source) values
  ('8b400000-0000-4000-8000-0000000000c1', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Sem dono', null, null, 'active', '6b400000-0000-4000-8000-0000000000a1', 'unrouted', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c2', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Da vendedora', '1b400000-0000-4000-8000-00000000000b', null, 'active', '6b400000-0000-4000-8000-0000000000a2', 'assigned', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c3', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Na fila', null, '3b400000-0000-4000-8000-00000000000a', 'active', '6b400000-0000-4000-8000-0000000000a3', 'queued', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c5', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Academy', null, null, 'active', '6b400000-0000-4000-8000-0000000000a5', 'unrouted', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c6', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Perdido', null, null, 'lost', '6b400000-0000-4000-8000-0000000000a6', 'unrouted', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c7', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Falha', null, null, 'active', '6b400000-0000-4000-8000-0000000000a7', 'unrouted', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c8', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Unidade', null, null, 'active', '6b400000-0000-4000-8000-0000000000a8', 'unrouted', 'ai_outbound_active'),
  ('8b400000-0000-4000-8000-0000000000c9', '2b400000-0000-4000-8000-00000000000a', '7b400000-0000-4000-8000-00000000000a', '7c400000-0000-4000-8000-00000000000a',
   'Campanha', null, null, 'active', '6b400000-0000-4000-8000-0000000000a9', 'unrouted', 'campaign_qualified_reply');
insert into private.eva_lead_commercial_assignments(empresa_id, lead_id, seller_user_id, rule_snapshot, assigned_by, reason, active) values
  ('2b400000-0000-4000-8000-00000000000a', '8b400000-0000-4000-8000-0000000000c8', '1b400000-0000-4000-8000-00000000000b',
   '{}'::jsonb, '1b400000-0000-4000-8000-00000000000a', 'Fixture de unidade', true);
set local session_replication_role = origin;

create function pg_temp.act_as(p_user uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', p_user::text, true),
         set_config('request.jwt.claims', json_build_object('sub', p_user, 'role', 'authenticated')::text, true);
$$;
create function pg_temp.pause(p_conversation uuid, p_key text) returns text language sql as $$
  select public.eva_conversation_takeover(p_conversation, 'CONVERSATION_TAKEOVER', null, p_key)->>'leadOwner';
$$;

select pg_temp.act_as('1b400000-0000-4000-8000-00000000000a');

-- ── Lead sem dono: quem clicou vira dono, mesmo fora do funil ──────────────────────────────
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a1', 'owner-a1'), 'claimed',
  'lead sem dono: a pausa devolve claimed');
select extensions.is(
  (select assigned_seller_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  '1b400000-0000-4000-8000-00000000000a'::uuid, 'quem clicou vira o vendedor do lead');
select extensions.is(
  (select routing_status from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  'assigned', 'o lead sai de unrouted');
select extensions.ok(
  (select seller_assigned_at is not null from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  'a atribuição fica datada');
select extensions.ok(exists(select 1 from public.pipeline_sellers
    where pipeline_id = '7b400000-0000-4000-8000-00000000000a' and seller_id = '1b400000-0000-4000-8000-00000000000a'),
  'quem assumiu entra no funil do lead, que a FK exige');
select extensions.is(
  (select human_owner_user_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  '1b400000-0000-4000-8000-00000000000a'::uuid, 'a marca Com vendedor mostra quem assumiu');
select extensions.is(
  (select owner from public.eva_lead_attribution where lead_id = '8b400000-0000-4000-8000-0000000000c1'),
  'VENDEDOR:1b400000-0000-4000-8000-00000000000a', 'a atribuição comercial acompanha o dono');
select extensions.ok(exists(select 1 from public.crm_lead_audit_events
    where lead_id = '8b400000-0000-4000-8000-0000000000c1' and action = 'lead_claimed_on_takeover'
      and actor_user_id = '1b400000-0000-4000-8000-00000000000a'),
  'a troca fica na auditoria do lead');
select extensions.is(
  (select payload->>'lead_owner' from public.eva_event_ledger
    where aggregate_id = '6b400000-0000-4000-8000-0000000000a1' and event_type = 'conversation.human_takeover'),
  'claimed', 'o razão registra o resultado');

-- Repetir a mesma chave não refaz nada.
select extensions.is(
  (public.eva_conversation_takeover('6b400000-0000-4000-8000-0000000000a1', 'CONVERSATION_TAKEOVER', null, 'owner-a1')->>'replayed'),
  'true', 'a mesma chave é replay');

-- ── Devolver à EVA: tira a marca e mantém o vendedor ───────────────────────────────────────
select extensions.lives_ok(
  $$select public.eva_conversation_return_to_ai('6b400000-0000-4000-8000-0000000000a1', 'Cliente vai pensar', 'FOLLOW_UP', 'EVA retoma amanhã', null, 'owner-a1-return')$$,
  'quem assumiu devolve à EVA');
select extensions.is(
  (select human_owner_since from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  null::timestamptz, 'de volta à EVA, a marca Com vendedor some');
select extensions.is(
  (select assigned_seller_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c1'),
  '1b400000-0000-4000-8000-00000000000a'::uuid, 'o lead continua com o vendedor');

-- ── Lead com dono: pausar não troca o dono nem a comissão ──────────────────────────────────
select pg_temp.act_as('1b400000-0000-4000-8000-00000000000b');
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a2', 'owner-a2-seller'), 'already_owner',
  'a vendedora assume o próprio lead');
select pg_temp.act_as('1b400000-0000-4000-8000-00000000000a');
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a2', 'owner-a2'), 'other_owner',
  'lead de outra pessoa: o dono não muda');
select extensions.is(
  (select assigned_seller_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c2'),
  '1b400000-0000-4000-8000-00000000000b'::uuid, 'a vendedora segue dona');
select extensions.is(
  (select human_owner_user_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c2'),
  '1b400000-0000-4000-8000-00000000000a'::uuid, 'a marca mostra quem está cuidando agora');
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a8', 'owner-a8'), 'unit_owner',
  'lead de unidade comercial: a pausa não toma o lead');
select extensions.is(
  (select assigned_seller_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c8'),
  null::uuid, 'o lead da unidade fica como estava');

-- ── Lead na fila: sai da fila com o rastro ─────────────────────────────────────────────────
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a3', 'owner-a3'), 'claimed',
  'lead na fila também vira de quem assumiu');
select extensions.is(
  (select lead_queue_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c3'),
  null::uuid, 'o lead sai da fila');
select extensions.is(
  (select claimed_from_queue_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c3'),
  '3b400000-0000-4000-8000-00000000000a'::uuid, 'e guarda de qual fila saiu');

-- ── A pausa sempre vale ────────────────────────────────────────────────────────────────────
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a4', 'owner-a4'), 'no_lead',
  'conversa sem lead: pausa normal');
select extensions.ok(
  (select agent_paused from public.conversations where id = '6b400000-0000-4000-8000-0000000000a4'),
  'a conversa sem lead fica pausada');

select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a6', 'owner-a6'), 'lead_closed',
  'lead perdido não ganha dono');

insert into academy.eva_lead_release_policies(empresa_id, mode)
values ('2b400000-0000-4000-8000-00000000000a', 'enforce');
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a5', 'owner-a5'), 'academy_blocked',
  'Academy bloqueando: a pausa vale e o lead fica sem dono');
select extensions.ok(
  (select agent_paused from public.conversations where id = '6b400000-0000-4000-8000-0000000000a5'),
  'a conversa fica pausada mesmo com a Academy bloqueando');
select extensions.is(
  (select assigned_seller_id from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c5'),
  null::uuid, 'o lead bloqueado segue sem dono');
delete from academy.eva_lead_release_policies where empresa_id = '2b400000-0000-4000-8000-00000000000a';

-- Lead de campanha: a trigger de presença decide e a RPC conta o que aconteceu.
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a9', 'owner-a9'), 'rerouted',
  'lead de campanha sem vendedor online: a trigger decide');
select extensions.ok(
  (select agent_paused from public.conversations where id = '6b400000-0000-4000-8000-0000000000a9'),
  'a conversa de campanha fica pausada');

-- Erro inesperado no dono não derruba a pausa: fica no razão, sem dono pela metade.
create function pg_temp.fail_lead_update() returns trigger language plpgsql as $$
begin
  raise exception 'falha simulada' using errcode = 'P0001';
end $$;
create trigger eva_takeover_test_fail before update on public.crm_leads
  for each row when (old.id = '8b400000-0000-4000-8000-0000000000c7')
  execute function pg_temp.fail_lead_update();
select extensions.is(pg_temp.pause('6b400000-0000-4000-8000-0000000000a7', 'owner-a7'), 'failed:P0001',
  'erro no dono volta como falha, sem exceção');
select extensions.ok(
  (select agent_paused from public.conversations where id = '6b400000-0000-4000-8000-0000000000a7'),
  'a conversa fica pausada mesmo com erro no dono');
select extensions.is(
  (select payload->>'lead_owner' from public.eva_event_ledger
    where aggregate_id = '6b400000-0000-4000-8000-0000000000a7' and event_type = 'conversation.human_takeover'),
  'failed:P0001', 'a falha fica no razão com o SQLSTATE');
select extensions.is(
  (select human_owner_since from public.crm_leads where id = '8b400000-0000-4000-8000-0000000000c7'),
  null::timestamptz, 'nada fica gravado pela metade');

-- ── Só as RPCs chamam o ajudante ───────────────────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_conversation_takeover_claim_lead(uuid, uuid, uuid)', 'execute'),
  'usuário logado não chama o ajudante direto');
select extensions.ok(
  not has_function_privilege('service_role', 'private.eva_conversation_takeover_claim_lead(uuid, uuid, uuid)', 'execute'),
  'service_role também não');

select * from extensions.finish();
rollback;
