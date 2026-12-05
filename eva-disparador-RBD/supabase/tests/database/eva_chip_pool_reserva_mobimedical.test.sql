-- 20261025190100_eva_chip_pool_reserva_mobimedical: 30% do limite para atendimento e OTP,
-- disparo até 70%, só na empresa aplicada. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

insert into auth.users(id, email) values
  ('c5000000-0000-4000-8000-0000000000c1', 'reserva-chips-dono@example.invalid');
insert into public.crm_empresas(id, name, slug, active) values
  ('c5100000-0000-4000-8000-000000000001', 'Reserva MobiMedical', 'reserva-chips-mobi', true),
  ('c5100000-0000-4000-8000-000000000002', 'Outra empresa', 'reserva-chips-outra', true);
insert into public.devices(id, user_id, name, instance_name, provider, status, phone_number) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip mobi', 'reservachips-a', 'uazapi', 'connected', '5541900000051'),
  ('c5300000-0000-4000-8000-00000000000b', 'c5000000-0000-4000-8000-0000000000c1',
   'Chip outra', 'reservachips-b', 'uazapi', 'connected', '5541900000052');
insert into public.device_empresa_assignments(device_id, empresa_id) values
  ('c5300000-0000-4000-8000-00000000000a', 'c5100000-0000-4000-8000-000000000001'),
  ('c5300000-0000-4000-8000-00000000000b', 'c5100000-0000-4000-8000-000000000002');

-- ── 1. Função fechada e padrão global intacto ────────────────────────────────────────────
select extensions.ok(
  not has_function_privilege('authenticated', 'private.eva_chip_pool_apply_reserve_20261025(uuid)', 'EXECUTE')
  and not has_function_privilege('anon', 'private.eva_chip_pool_apply_reserve_20261025(uuid)', 'EXECUTE'),
  'o navegador não aplica a reserva');
select extensions.is(
  (select row(s.otp_pct, s.reply_min_pct, s.blast_max_pct)::text
     from private.eva_chip_pool_settings_for('c5100000-0000-4000-8000-000000000001') s),
  '(20,30,50)', 'antes de aplicar a empresa usa o padrão global 20/30/50');
select extensions.is(
  private.eva_chip_pool_apply_reserve_20261025('c5100000-0000-4000-8000-0000000000ff')->>'reason',
  'empresa_not_found', 'empresa inexistente não grava nada');

-- ── 2. Aplicar ───────────────────────────────────────────────────────────────────────────
insert into private.eva_chip_pool_settings(empresa_id, daily_limit, otp_spill_hour)
values ('c5100000-0000-4000-8000-000000000001', 300, 21);
select extensions.is(
  (private.eva_chip_pool_apply_reserve_20261025('c5100000-0000-4000-8000-000000000001')->>'applied')::boolean,
  true, 'aplica a reserva na empresa');
select extensions.is(
  (select row(s.daily_limit, s.otp_pct, s.reply_min_pct, s.blast_max_pct, s.otp_spill_hour)::text
     from private.eva_chip_pool_settings s where s.empresa_id = 'c5100000-0000-4000-8000-000000000001'),
  '(300,10,20,70,21)', '10% OTP + 20% respostas = 30% reservados; limite e horário já configurados ficam');
select extensions.is(
  (select count(*)::integer from private.eva_chip_pool_audit
    where empresa_id = 'c5100000-0000-4000-8000-000000000001' and action = 'settings'),
  1, 'a mudança fica na trilha do grupo');
select extensions.is(
  private.eva_chip_pool_apply_reserve_20261025('c5100000-0000-4000-8000-000000000001')->>'reason',
  'already_applied', 'rodar de novo não muda nem audita outra vez');
select extensions.is(
  (select count(*)::integer from private.eva_chip_pool_audit
    where empresa_id = 'c5100000-0000-4000-8000-000000000001'),
  1, 'continua uma linha na trilha');

-- ── 3. Cota resultante ───────────────────────────────────────────────────────────────────
select extensions.is(
  private.eva_chip_pool_capacity('c5300000-0000-4000-8000-00000000000a', timestamptz '2026-10-25 10:00-03')->'caps',
  '{"otp": 30, "replyMin": 60, "blast": 210}'::jsonb,
  'chip da empresa: 30 de OTP, 60 garantidas de resposta e 210 de disparo (70% de 300)');
select extensions.is(
  (private.eva_chip_pool_capacity('c5300000-0000-4000-8000-00000000000a', timestamptz '2026-10-25 10:00-03')->'remaining'->>'blast')::integer,
  210, 'com o dia vazio o disparo chega a 70% e nunca come a reserva de 30%');
select extensions.is(
  private.eva_chip_pool_capacity('c5300000-0000-4000-8000-00000000000b', timestamptz '2026-10-25 10:00-03')->'caps',
  '{"otp": 40, "replyMin": 60, "blast": 100}'::jsonb,
  'chip de outra empresa segue o padrão global');

select * from extensions.finish();
rollback;
