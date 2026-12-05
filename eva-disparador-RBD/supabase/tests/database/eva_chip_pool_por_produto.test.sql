-- 20261025190300_eva_chip_pool_por_produto: dentro da empresa o grupo de chips é por produto.
-- Empresa X com chips A e B (MOBIMEDICAL), P (FREEMOBI) e N (sem produto). Fixtures
-- sintéticas, desfeitas no rollback; nenhum provedor real.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

alter table public.conversations
  add column if not exists campaign_id uuid,
  add column if not exists blast_contact_id uuid;

insert into auth.users(id, email) values
  ('c8000000-0000-4000-8000-0000000000c1', 'pool-produto-dono@example.invalid');
insert into public.profiles(id, name, active) values
  ('c8000000-0000-4000-8000-0000000000c1', 'Dono', true)
on conflict (id) do update set active = true;
insert into public.crm_empresas(id, name, slug, active) values
  ('c8100000-0000-4000-8000-00000000000a', 'Pool por produto', 'pool-por-produto', true);
insert into public.crm_empresa_members(empresa_id, user_id, role) values
  ('c8100000-0000-4000-8000-00000000000a', 'c8000000-0000-4000-8000-0000000000c1', 'operator')
on conflict (empresa_id, user_id) do update set active = true;
insert into public.agents(id, user_id, empresa_id, name, type, status) values
  ('c8200000-0000-4000-8000-0000000000a1', 'c8000000-0000-4000-8000-0000000000c1',
   'c8100000-0000-4000-8000-00000000000a', 'SPIN', 'receptive', 'active');
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c8300000-0000-4000-8000-00000000000a', 'c8000000-0000-4000-8000-0000000000c1', 'Chip A', 'produto-a', 'uazapi', 'connected', '5541900000801'),
  ('c8300000-0000-4000-8000-00000000000b', 'c8000000-0000-4000-8000-0000000000c1', 'Chip B', 'produto-b', 'uazapi', 'connected', '5541900000802'),
  ('c8300000-0000-4000-8000-0000000000aa', 'c8000000-0000-4000-8000-0000000000c1', 'Chip P', 'produto-p', 'uazapi', 'connected', '5541900000803'),
  ('c8300000-0000-4000-8000-0000000000ee', 'c8000000-0000-4000-8000-0000000000c1', 'Chip N', 'produto-n', 'uazapi', 'connected', '5541900000804');
insert into public.device_empresa_assignments(device_id, empresa_id, product_key) values
  ('c8300000-0000-4000-8000-00000000000a', 'c8100000-0000-4000-8000-00000000000a', 'MOBIMEDICAL'),
  ('c8300000-0000-4000-8000-00000000000b', 'c8100000-0000-4000-8000-00000000000a', 'MOBIMEDICAL'),
  ('c8300000-0000-4000-8000-0000000000aa', 'c8100000-0000-4000-8000-00000000000a', 'FREEMOBI'),
  ('c8300000-0000-4000-8000-0000000000ee', 'c8100000-0000-4000-8000-00000000000a', null);
set local session_replication_role = replica;
insert into public.conversations(id, agent_id, device_id, empresa_id, contact_number, status, last_message_at) values
  ('c8500000-0000-4000-8000-000000000001', 'c8200000-0000-4000-8000-0000000000a1',
   'c8300000-0000-4000-8000-00000000000a', 'c8100000-0000-4000-8000-00000000000a', '5541988880801', 'active', now()),
  ('c8500000-0000-4000-8000-000000000002', 'c8200000-0000-4000-8000-0000000000a1',
   'c8300000-0000-4000-8000-0000000000aa', 'c8100000-0000-4000-8000-00000000000a', '5541988880802', 'active', now());
set local session_replication_role = origin;

create function pg_temp.same(a uuid, b uuid) returns boolean language sql as $$
  select private.eva_chip_router_same_pool('c8100000-0000-4000-8000-00000000000a', a, b) $$;
create function pg_temp.otp() returns uuid language sql as $$
  select private.eva_chip_router_otp_device('c8100000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-00000000000a') $$;

-- ── 1. Flag desligada: nada muda ─────────────────────────────────────────────────────────
select extensions.ok(pg_temp.same('c8300000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-00000000000a')
  and not pg_temp.same('c8300000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-00000000000b'),
  'roteador desligado: só o mesmo chip é do mesmo grupo');
select extensions.is(pg_temp.otp(), 'c8300000-0000-4000-8000-00000000000a'::uuid,
  'roteador desligado: o OTP sai do chip configurado');
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_chip_device_product(uuid,uuid)', 'EXECUTE'),
  'o navegador não chama a função nova');

-- ── 2. Mesmo grupo só no mesmo produto ───────────────────────────────────────────────────
insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled) values
  ('c8100000-0000-4000-8000-00000000000a', 'eva.chips_roteador', true);
select extensions.ok(pg_temp.same('c8300000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-00000000000b'),
  'A e B (MobiMedical) são do mesmo grupo');
select extensions.ok(not pg_temp.same('c8300000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-0000000000aa'),
  'A (MobiMedical) e P (FreeMobi) não são do mesmo grupo');
select extensions.ok(not pg_temp.same('c8300000-0000-4000-8000-00000000000a', 'c8300000-0000-4000-8000-0000000000ee'),
  'chip sem produto não entra no grupo da MobiMedical');
select extensions.is(
  (select array_agg(c order by c) from private.eva_chip_router_candidates(
     'c8100000-0000-4000-8000-00000000000a', 'reply', null, 'c8300000-0000-4000-8000-00000000000a') c),
  array['c8300000-0000-4000-8000-00000000000b'::uuid],
  'A caiu: só B é candidato a assumir a resposta');
select extensions.is(
  (select count(*)::integer from private.eva_chip_router_candidates('c8100000-0000-4000-8000-00000000000a', 'reply') c),
  4, 'sem chip de referência ("existe chip saudável?") a empresa toda conta');

-- ── 3. Troca de chip na resposta fica no produto ─────────────────────────────────────────
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select extensions.is(
  public.eva_chip_router_reply_device('c8500000-0000-4000-8000-000000000001', 'c8300000-0000-4000-8000-00000000000a', true)->>'deviceId',
  'c8300000-0000-4000-8000-00000000000b', 'conversa da MobiMedical sai do A para o B');
update public.devices set status = 'disconnected' where id = 'c8300000-0000-4000-8000-00000000000a';
select extensions.is(
  public.eva_chip_router_reply_device('c8500000-0000-4000-8000-000000000001', 'c8300000-0000-4000-8000-00000000000b', true)->>'reason',
  'no_healthy_chip', 'A e B fora: a conversa da MobiMedical não vai para o chip da FreeMobi nem o sem produto');
select extensions.is(
  public.eva_chip_router_reply_device('c8500000-0000-4000-8000-000000000002', 'c8300000-0000-4000-8000-0000000000aa', true)->>'reason',
  'no_healthy_chip', 'conversa da FreeMobi também não vai para a MobiMedical nem o sem produto');

-- ── 4. OTP do portal fica no produto do chip configurado ────────────────────────────────
update public.devices set status = 'connected' where id = 'c8300000-0000-4000-8000-00000000000a';
select set_config('eva.chip_router_otp_phone', '5541988880802', true);
select extensions.is(pg_temp.otp(), 'c8300000-0000-4000-8000-00000000000a'::uuid,
  'paciente conversa pelo chip da FreeMobi: o OTP da MobiMedical não sai por ele');
select set_config('eva.chip_router_otp_phone', '', true);
update public.devices set status = 'disconnected' where id = 'c8300000-0000-4000-8000-00000000000a';
select extensions.is(pg_temp.otp(), 'c8300000-0000-4000-8000-00000000000b'::uuid,
  'chip configurado caiu: o OTP passa para o B, do mesmo produto');
update public.devices set status = 'disconnected' where id = 'c8300000-0000-4000-8000-00000000000b';
select extensions.is(pg_temp.otp(), 'c8300000-0000-4000-8000-00000000000a'::uuid,
  'A e B fora: o OTP fica no configurado e nunca vai para P ou N');

select * from extensions.finish();
rollback;
