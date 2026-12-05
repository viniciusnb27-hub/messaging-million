-- F50-U: a supervisora cadastra os próprios vendedores (20261031241200).
-- F52-S (20261031260200): o "preparar" passa a ser só do service_role, com o ator validado pela
-- edge (eva_franquia_meu_acesso) e conferido de novo no banco; a supervisora chamando o banco
-- direto não descobre se um e-mail existe.
-- Duas franquias sintéticas na mesma empresa e uma segunda empresa. Confere: flag desligada
-- recusa tudo; supervisor da unidade A não cadastra na B; vendedor e Diretoria não usam este
-- caminho; papel diferente de vendedor é recusado; e-mail de outra empresa recebe resposta
-- neutra; o vínculo grava equipe, papel vendedor e auditoria. Tudo é revertido no fim.
begin;

create extension if not exists pgtap with schema extensions;
select plan(49);

-- 1 Diretoria · 2 supervisora A (dona A) · 3 supervisor B (dono B) · 4 vendedor A (já na equipe)
-- 5 vendedor livre da empresa · 6 gestor comercial (sales_manager) da empresa
-- 7 vendedor de OUTRA empresa · 8 vendedor livre (para a B)
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
)
select ('f5050000-0000-0000-0000-00000000000' || n)::uuid, '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f50u-user-' || n || '@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now()
from generate_series(1, 8) n
on conflict (id) do nothing;

insert into public.profiles (id, name, email, active)
select ('f5050000-0000-0000-0000-00000000000' || n)::uuid,
  (array['Diretoria','Sup A','Sup B','Vend A','Livre','Gestor','Outra','Livre B'])[n],
  'f50u-user-' || n || '@example.test', true
from generate_series(1, 8) n
on conflict (id) do update set name = excluded.name, email = excluded.email, active = true;

insert into public.crm_empresas (id, name, slug, active) values
  ('f5050000-0000-0000-0000-000000000010', 'F50U Franquias', 'f50u-franquias', true),
  ('f5050000-0000-0000-0000-000000000020', 'F50U Outra', 'f50u-outra', true)
on conflict (id) do update set active = true;

insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
select 'f5050000-0000-0000-0000-000000000010', ('f5050000-0000-0000-0000-00000000000' || n)::uuid,
  case n when 1 then 'admin' when 5 then 'seller' when 8 then 'seller' when 6 then 'sales_manager'
    else 'operator' end, '{}'::jsonb, true
from unnest(array[1, 2, 3, 4, 5, 6, 8]) n
on conflict (empresa_id, user_id) do update set active = true, role = excluded.role;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('f5050000-0000-0000-0000-000000000020', 'f5050000-0000-0000-0000-000000000007', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;

insert into public.user_roles (user_id, role) values
  ('f5050000-0000-0000-0000-000000000001', 'c_level'),
  ('f5050000-0000-0000-0000-000000000002', 'franchise_manager'),
  ('f5050000-0000-0000-0000-000000000003', 'franchise_manager'),
  ('f5050000-0000-0000-0000-000000000004', 'seller'),
  ('f5050000-0000-0000-0000-000000000005', 'seller'),
  ('f5050000-0000-0000-0000-000000000006', 'seller'),
  ('f5050000-0000-0000-0000-000000000006', 'sales_manager'),
  ('f5050000-0000-0000-0000-000000000007', 'seller'),
  ('f5050000-0000-0000-0000-000000000008', 'seller')
on conflict do nothing;

insert into private.eva_c_level_owner(singleton, user_id, active, appointed_by, appointment_reason)
values (true, 'f5050000-0000-0000-0000-000000000001', true, 'f5050000-0000-0000-0000-000000000001', 'f50u pgTAP owner')
on conflict (singleton) do update set user_id = excluded.user_id, active = true,
  appointed_by = excluded.appointed_by, appointment_reason = excluded.appointment_reason,
  revoked_at = null, revoked_by = null, revocation_reason = null;

-- Duas franquias criadas pela Diretoria; o vendedor A já está na equipe A.
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select set_config('f50u.a', (public.eva_revenda_create('f5050000-0000-0000-0000-000000000010', 'Franquia A', 'F50U-A',
  'f5050000-0000-0000-0000-000000000002', 'f50u franquia A', 'f50u-create-a-01')->>'businessUnitId'), true);
select set_config('f50u.b', (public.eva_revenda_create('f5050000-0000-0000-0000-000000000010', 'Franquia B', 'F50U-B',
  'f5050000-0000-0000-0000-000000000003', 'f50u franquia B', 'f50u-create-b-01')->>'businessUnitId'), true);
select public.eva_revenda_team_member_set('f5050000-0000-0000-0000-000000000010', current_setting('f50u.a')::uuid,
  'f5050000-0000-0000-0000-000000000004', true, 'CLT', 'vendedor A entra', 'f50u-team-a-04');
reset role;
-- O service_role não tem sessão: nenhum auth.uid() vale nas chamadas do preparar abaixo.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);

-- ── 1. Flag nasce desligada; GRANTs ────────────────────────────────────────────────────────
select is((select enabled from private.eva_feature_flag_defaults
    where flag_key = 'eva.franquia_supervisor_cadastra_vendedor'), false, 'flag nasce desligada');
select ok(not has_function_privilege('anon',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text,uuid)', 'execute'), 'anon não prepara convite');
select ok(not has_function_privilege('authenticated',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text,uuid)', 'execute'),
  'F52-S: a supervisora não chama o preparar direto (só o servidor)');
select ok(has_function_privilege('service_role',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text,uuid)', 'execute'),
  'F52-S: o preparar é do service_role');
select ok(not has_function_privilege('authenticated',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text)', 'execute')
    and not has_function_privilege('service_role',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text)', 'execute')
    and not has_function_privilege('anon',
    'public.eva_franquia_supervisor_convite_preparar(uuid,uuid,text)', 'execute'),
  'F52-S: a versão antiga (3 argumentos) não executa para ninguém');
select ok(not has_function_privilege('service_role',
    'private.eva_franquia_supervisor_ator_de(uuid,uuid,uuid)', 'execute')
    and not has_function_privilege('authenticated',
    'private.eva_franquia_supervisor_ator_de(uuid,uuid,uuid)', 'execute'),
  'F52-S: a checagem de ator do servidor não é chamada direto');
select ok(not has_function_privilege('anon',
    'public.eva_franquia_supervisor_vendedor_vincular(uuid,uuid,uuid,text,boolean)', 'execute'), 'anon não vincula');
select ok(not has_function_privilege('authenticated',
    'private.eva_franquia_supervisor_ator(uuid,uuid)', 'execute'), 'checagem de ator não é chamada direto');
select ok(not has_function_privilege('authenticated',
    'private.eva_franquia_alvo_so_vendedor(uuid,uuid)', 'execute'), 'checagem de alvo não é chamada direto');

-- ── 2. Flag desligada recusa tudo, até a supervisora da própria unidade ────────────────────
set local role service_role;
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', 'f5050000-0000-0000-0000-000000000002')$$,
    current_setting('f50u.a')),
  '42501', 'franquia_supervisor_cadastro_desligado', 'flag desligada: preparar recusa');
reset role;
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000005', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_supervisor_cadastro_desligado', 'flag desligada: vincular recusa');
reset role;

insert into private.eva_feature_flag_overrides(empresa_id, flag_key, enabled)
values ('f5050000-0000-0000-0000-000000000010', 'eva.franquia_supervisor_cadastra_vendedor', true);

-- ── 3. A supervisora chamando o banco direto não descobre se o e-mail existe ───────────────
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'f50u-user-7@example.test', 'f5050000-0000-0000-0000-000000000002')$$,
    current_setting('f50u.a')),
  '42501', null, 'F52-S: supervisora chamando o preparar direto (4 argumentos): sem permissão');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'f50u-user-7@example.test')$$, current_setting('f50u.a')),
  '42501', null, 'F52-S: supervisora chamando a versão antiga (3 argumentos): sem permissão');
reset role;
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'f50u-user-7@example.test')$$, current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'F52-S: a versão antiga recusa sempre, até para o dono do banco');

-- ── 4. Preparar (service_role, ator 2 = supervisora A): criar, vincular, já na equipe e neutro
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, ' Novo.Vendedor@Example.test ', 'f5050000-0000-0000-0000-000000000002')->>'acao',
  'criar', 'e-mail sem conta: criar convite');
select ok(abs((public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
      current_setting('f50u.a')::uuid, 'novo@example.test', 'f5050000-0000-0000-0000-000000000002')->>'dbNowMs')::bigint
    - floor(extract(epoch from now()) * 1000)::bigint) < 1000,
  'F52-S: a resposta traz o horário do banco (dbNowMs = now())');
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-5@example.test', 'f5050000-0000-0000-0000-000000000002') - 'dbNowMs',
  jsonb_build_object('acao', 'vincular', 'userId', 'f5050000-0000-0000-0000-000000000005', 'externalEffects', false),
  'vendedor livre da mesma empresa: só vincular');
-- 20261115100000: conta com e-mail não confirmado (pode ter sido plantada) não é vinculada.
reset role;
update auth.users set email_confirmed_at = null where id = 'f5050000-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-5@example.test', 'f5050000-0000-0000-0000-000000000002') - 'dbNowMs',
  jsonb_build_object('acao', 'indisponivel', 'externalEffects', false),
  'e-mail não confirmado: não vincula');
reset role;
update auth.users set email_confirmed_at = now() where id = 'f5050000-0000-0000-0000-000000000005';
-- 20261116000000: profiles.email trocado para o e-mail de outra pessoa não aponta para esta conta.
update public.profiles set email = 'f50u-alvo@example.test' where id = 'f5050000-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-alvo@example.test', 'f5050000-0000-0000-0000-000000000002') - 'dbNowMs',
  jsonb_build_object('acao', 'indisponivel', 'externalEffects', false),
  'perfil com e-mail de outra pessoa: não vincula');
reset role;
update public.profiles set email = 'f50u-user-5@example.test' where id = 'f5050000-0000-0000-0000-000000000005';
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-4@example.test', 'f5050000-0000-0000-0000-000000000002')->>'acao',
  'ja_na_equipe', 'quem já está na equipe A');
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'F50U-USER-7@example.test', 'f5050000-0000-0000-0000-000000000002') - 'dbNowMs',
  jsonb_build_object('acao', 'indisponivel', 'externalEffects', false),
  'e-mail de outra empresa: resposta neutra, sem id');
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-6@example.test', 'f5050000-0000-0000-0000-000000000002') - 'dbNowMs',
  jsonb_build_object('acao', 'indisponivel', 'externalEffects', false),
  'gestor comercial da empresa: resposta neutra');
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-3@example.test', 'f5050000-0000-0000-0000-000000000002')->>'acao',
  'indisponivel', 'supervisor de outra unidade: resposta neutra');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'sem-arroba', 'f5050000-0000-0000-0000-000000000002')$$,
    current_setting('f50u.a')),
  '22023', 'franquia_cadastro_incompleto', 'e-mail inválido recusa');
-- Conta que já existe nunca recebe 'criar' (a edge só convida no 'criar'): nem de outra empresa,
-- nem com outro papel, nem vendedor de outra franquia.
select ok((select bool_and(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
      current_setting('f50u.a')::uuid, e, 'f5050000-0000-0000-0000-000000000002')->>'acao' <> 'criar')
    from unnest(array['f50u-user-7@example.test', 'f50u-user-6@example.test', 'f50u-user-3@example.test',
      'f50u-user-1@example.test']) e),
  'conta existente nunca volta como criar');
reset role;
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, gen_random_uuid(), 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'usuário que não existe: a mesma recusa do indisponível');
reset role;

-- Vendedor interno da Yatta: da empresa, papel seller, ativo numa equipe que não é de franquia.
insert into auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) values ('f5050000-0000-0000-0000-000000000009', '00000000-0000-0000-0000-000000000000',
  'authenticated', 'authenticated', 'f50u-user-9@example.test', 'not-used', now(),
  '{"provider":"email"}', '{}'::jsonb, now(), now())
on conflict (id) do nothing;
insert into public.profiles (id, name, email, active)
values ('f5050000-0000-0000-0000-000000000009', 'Interno Yatta', 'f50u-user-9@example.test', true)
on conflict (id) do update set active = true;
insert into public.crm_empresa_members (empresa_id, user_id, role, permissions, active)
values ('f5050000-0000-0000-0000-000000000010', 'f5050000-0000-0000-0000-000000000009', 'seller', '{}'::jsonb, true)
on conflict (empresa_id, user_id) do update set active = true;
insert into public.user_roles (user_id, role) values ('f5050000-0000-0000-0000-000000000009', 'seller')
on conflict do nothing;
insert into public.commercial_teams(id, empresa_id, name, supervisor_user_id, active)
values ('f5050000-0000-0000-0000-000000000501', 'f5050000-0000-0000-0000-000000000010', 'Equipe interna',
  'f5050000-0000-0000-0000-000000000001', true);
insert into public.commercial_team_members(team_id, seller_user_id, active)
values ('f5050000-0000-0000-0000-000000000501', 'f5050000-0000-0000-0000-000000000009', true);

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f50u-user-9@example.test', 'f5050000-0000-0000-0000-000000000002')->>'acao',
  'indisponivel', 'vendedor interno da Yatta: resposta neutra, sem id');

-- ── 5. Ator conferido no banco com o id recebido da edge ───────────────────────────────────
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', 'f5050000-0000-0000-0000-000000000002')$$,
    current_setting('f50u.b')),
  '42501', 'franquia_sem_acesso', 'supervisora A não prepara convite na B');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', 'f5050000-0000-0000-0000-000000000004')$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'vendedor não prepara convite');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', 'f5050000-0000-0000-0000-000000000001')$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'Diretoria usa Usuários, não este caminho');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', null)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'sem ator validado: recusa');
select throws_ok(format($$select public.eva_franquia_supervisor_convite_preparar(
    'f5050000-0000-0000-0000-000000000010', %L, 'novo@example.test', 'f5050000-0000-0000-0000-000000000007')$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'ator de outra empresa: recusa');
reset role;

-- ── 6. Vincular: unidade errada e alvo indisponível ────────────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000009', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'vendedor interno da Yatta não entra na franquia');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000008', 'MEI', true)$$,
    current_setting('f50u.b')),
  '42501', 'franquia_sem_acesso', 'supervisora A não vincula na B');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000020', %L, 'f5050000-0000-0000-0000-000000000007', 'MEI', true)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_supervisor_cadastro_desligado', 'outra empresa (flag dela desligada) recusa');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000006', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'gestor comercial não entra como vendedor');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000003', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'supervisor (franchise_manager) não entra como vendedor');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000007', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'vendedor de outra empresa não entra');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000002', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_vendedor_indisponivel', 'a supervisora não se cadastra como vendedora');
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000005', 'ESTAGIO', false)$$,
    current_setting('f50u.a')),
  '22023', 'franquia_cadastro_incompleto', 'contrato fora de CLT/PJ/MEI recusa');
reset role;

-- ── 7. Vendedor e Diretoria não vinculam por este caminho ──────────────────────────────────
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000004","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000005', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'vendedor não cadastra ninguém');
reset role;
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000001","role":"authenticated"}', true);
set local role authenticated;
select throws_ok(format($$select public.eva_franquia_supervisor_vendedor_vincular(
    'f5050000-0000-0000-0000-000000000010', %L, 'f5050000-0000-0000-0000-000000000005', 'MEI', false)$$,
    current_setting('f50u.a')),
  '42501', 'franquia_sem_acesso', 'Diretoria usa Usuários, não este caminho');
reset role;

-- ── 8. Caminho feliz: vendedor livre entra só na equipe A, como vendedor, com auditoria ────
select set_config('request.jwt.claims', '{"sub":"f5050000-0000-0000-0000-000000000002","role":"authenticated"}', true);
set local role authenticated;
select is(public.eva_franquia_supervisor_vendedor_vincular('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.a')::uuid, 'f5050000-0000-0000-0000-000000000005', 'mei', true)->>'origem',
  'convite_novo', 'supervisora A cadastra o vendedor na própria unidade');
reset role;
select is((select m.active::text || ':' || m.contract_type from public.commercial_team_members m
    join private.eva_business_units u on u.source_commercial_team_id = m.team_id
    where u.id = current_setting('f50u.a')::uuid and m.seller_user_id = 'f5050000-0000-0000-0000-000000000005'),
  'true:MEI', 'entra ativo e MEI na equipe A');
select is((select count(*)::integer from public.commercial_team_members m
    join private.eva_business_units u on u.source_commercial_team_id = m.team_id
    where u.id = current_setting('f50u.b')::uuid and m.seller_user_id = 'f5050000-0000-0000-0000-000000000005'),
  0, 'não entra na equipe B');
select is((select f.papel || ':' || f.disponivel::text || ':' || f.cadastrado_por::text
    from private.eva_franquia_membros f
    where f.business_unit_id = current_setting('f50u.a')::uuid
      and f.user_id = 'f5050000-0000-0000-0000-000000000005'),
  'vendedor:false:f5050000-0000-0000-0000-000000000002',
  'papel vendedor, indisponível até o primeiro acesso, cadastrado pela supervisora');
select is((select count(*)::integer from public.eva_event_ledger e
    where e.empresa_id = 'f5050000-0000-0000-0000-000000000010'
      and e.event_type = 'franquia.supervisor_cadastrou_vendedor'
      and e.aggregate_id = current_setting('f50u.a')::uuid
      and e.actor_user_id = 'f5050000-0000-0000-0000-000000000002'
      and e.payload->>'userId' = 'f5050000-0000-0000-0000-000000000005'
      and e.occurred_at is not null),
  1, 'auditoria: quem, quando e qual unidade');
select ok((select not (e.payload ? 'email') and not (e.payload ? 'phone') from public.eva_event_ledger e
    where e.event_type = 'franquia.supervisor_cadastrou_vendedor'
      and e.aggregate_id = current_setting('f50u.a')::uuid limit 1),
  'auditoria sem e-mail nem celular');

-- Depois de entrar na A, o supervisor B recebe resposta neutra para o mesmo e-mail.
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is(public.eva_franquia_supervisor_convite_preparar('f5050000-0000-0000-0000-000000000010',
    current_setting('f50u.b')::uuid, 'f50u-user-5@example.test', 'f5050000-0000-0000-0000-000000000003')->>'acao',
  'indisponivel', 'vendedor já ativo em outra franquia: neutro para o supervisor B');
reset role;

select * from finish();
rollback;
