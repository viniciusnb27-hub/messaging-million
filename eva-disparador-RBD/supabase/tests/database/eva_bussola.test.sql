-- Bússola (20261109100000): sigilo do nível dono contra admin e c_level, regras de confirmação,
-- substituição, triagem e leitura pela IA. Dados sintéticos, desfeitos no fim.
-- Nunca rodar em projeto remoto.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create or replace function pg_temp.ok(p_value boolean, p_message text) returns void
language plpgsql as $$
begin
  if p_value is distinct from true then
    raise exception 'ASSERTION FAILED: %', p_message;
  end if;
end;
$$;

create or replace function pg_temp.expect_error(p_sql text, p_expected text) returns void
language plpgsql as $$
declare
  v_message text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text;
    if position(p_expected in v_message) = 0 then
      raise exception 'ASSERTION FAILED: expected %, got "%" for: %', p_expected, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_expected, p_sql;
end;
$$;

create or replace function pg_temp.as_user(p_user uuid) returns void
language sql as $$
  select set_config('request.jwt.claims',
    case when p_user is null then '' else jsonb_build_object('sub', p_user, 'role', 'authenticated')::text end,
    true);
$$;

-- Equipe: dono, diretor com c_level e admin, vendedor, pessoa de fora.
insert into auth.users (id, aud, role, email, created_at, updated_at) values
  ('b5000000-0000-4000-8000-000000000001', 'authenticated', 'authenticated', 'b5-dono@example.test', now(), now()),
  ('b5000000-0000-4000-8000-000000000002', 'authenticated', 'authenticated', 'b5-diretor@example.test', now(), now()),
  ('b5000000-0000-4000-8000-000000000003', 'authenticated', 'authenticated', 'b5-vendedor@example.test', now(), now()),
  ('b5000000-0000-4000-8000-000000000004', 'authenticated', 'authenticated', 'b5-fora@example.test', now(), now());
insert into public.profiles (id, name, active) values
  ('b5000000-0000-4000-8000-000000000001', 'Dono', true),
  ('b5000000-0000-4000-8000-000000000002', 'Diretor', true),
  ('b5000000-0000-4000-8000-000000000003', 'Vendedor', true),
  ('b5000000-0000-4000-8000-000000000004', 'Fora', true)
on conflict (id) do update set name = excluded.name, active = true;
insert into public.crm_empresas (id, name, slug, active) values
  ('b5100000-0000-4000-8000-000000000001', 'Bússola A', 'bussola-a-teste', true);
insert into public.crm_empresa_members (empresa_id, user_id, role, active) values
  ('b5100000-0000-4000-8000-000000000001', 'b5000000-0000-4000-8000-000000000001', 'c_level', true),
  ('b5100000-0000-4000-8000-000000000001', 'b5000000-0000-4000-8000-000000000002', 'c_level', true),
  ('b5100000-0000-4000-8000-000000000001', 'b5000000-0000-4000-8000-000000000003', 'seller', true)
on conflict (empresa_id, user_id) do update set role = excluded.role, active = true;
insert into public.user_roles (user_id, role) values
  ('b5000000-0000-4000-8000-000000000001', 'c_level'),
  ('b5000000-0000-4000-8000-000000000002', 'admin'),
  ('b5000000-0000-4000-8000-000000000002', 'c_level')
on conflict do nothing;
insert into private.eva_c_level_owner(singleton, user_id, appointment_reason)
values (true, 'b5000000-0000-4000-8000-000000000001', 'Synthetic Bússola test')
on conflict (singleton) do update set user_id = excluded.user_id;

-- Sem grant para a API.
select pg_temp.ok(not has_table_privilege('authenticated', 'private.eva_bussola_records', 'select'), 'authenticated não lê a tabela');
select pg_temp.ok(not has_table_privilege('service_role', 'private.eva_bussola_records', 'select'), 'service_role não lê a tabela');
select pg_temp.ok(not has_function_privilege('anon', 'public.eva_bussola_list(uuid,text,text,uuid,boolean,text,integer,integer)', 'execute'), 'anon não chama a lista');

-- Sigilo do nível dono.
select pg_temp.as_user('b5000000-0000-4000-8000-000000000001');
create temp table t_ids(k text primary key, id uuid) on commit drop;
insert into t_ids values
  ('secret', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Sigilo do dono','texto sigiloso','contrato','owner')->>'id')::uuid),
  ('board', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Fato da diretoria',null,'ata')->>'id')::uuid),
  ('ops', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Preço do plano',null,'tabela','operations')->>'id')::uuid);
select public.eva_bussola_confirm('b5100000-0000-4000-8000-000000000001', id) from t_ids;

select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')->>'accessLevel') = 'owner', 'dono tem nível owner');
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')->>'total')::int = 3, 'dono vê os 3');
select pg_temp.ok(position('Sigilo do dono' in public.eva_bussola_ai_read('b5100000-0000-4000-8000-000000000001')::text) > 0, 'IA autenticada pelo dono lê o sigilo');

-- Diretor com admin e c_level não lê, não altera e não descobre o registro do dono.
select pg_temp.as_user('b5000000-0000-4000-8000-000000000002');
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')->>'accessLevel') = 'board', 'admin não dono é board');
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')->>'total')::int = 2, 'admin não dono vê 2');
select pg_temp.ok(position('Sigilo' in public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')::text) = 0, 'lista não vaza o sigilo');
select pg_temp.ok(position('Sigilo' in public.eva_bussola_ai_read('b5100000-0000-4000-8000-000000000001')::text) = 0, 'IA não vaza o sigilo');
select pg_temp.ok(position('Sigilo' in public.eva_bussola_list('b5100000-0000-4000-8000-000000000001',p_search=>'Sigilo')::text) = 0, 'busca não vaza o sigilo');
select pg_temp.expect_error(format($q$select public.eva_bussola_archive('b5100000-0000-4000-8000-000000000001','%s','x')$q$, (select id from t_ids where k = 'secret')), 'BUSSOLA-404');
select pg_temp.expect_error(format($q$select public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Fato novo',null,null,'board',null,null,null,null,'%s')$q$, (select id from t_ids where k = 'secret')), 'BUSSOLA-404');
select pg_temp.expect_error($q$select public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Tenta nível dono',null,null,'owner')$q$, 'BUSSOLA-403');

-- Vendedor só vê operação e não escreve; quem é de fora não entra.
select pg_temp.as_user('b5000000-0000-4000-8000-000000000003');
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')->>'total')::int = 1, 'vendedor vê 1');
select pg_temp.expect_error($q$select public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','idea','Ideia do vendedor')$q$, 'BUSSOLA-403');
select pg_temp.as_user('b5000000-0000-4000-8000-000000000004');
select pg_temp.expect_error($q$select public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')$q$, 'BUSSOLA-403');
select pg_temp.as_user(null);
select pg_temp.expect_error($q$select public.eva_bussola_list('b5100000-0000-4000-8000-000000000001')$q$, 'BUSSOLA-403');

-- A IA propõe, a pessoa confirma.
insert into private.eva_bussola_records(empresa_id, kind, title, state, author_kind)
values ('b5100000-0000-4000-8000-000000000001', 'risk', 'Risco proposto pela IA', null, 'ai');
select pg_temp.expect_error($q$insert into private.eva_bussola_records(empresa_id,kind,title,status,author_kind) values('b5100000-0000-4000-8000-000000000001','risk','Risco vigente da IA','active','ai')$q$, 'BUSSOLA-AI-MUST-PROPOSE');
select pg_temp.expect_error($q$update private.eva_bussola_records set status='active' where title='Risco proposto pela IA'$q$, 'BUSSOLA-AI-NEEDS-PERSON');
select pg_temp.expect_error($q$update private.eva_bussola_records set author_kind='person' where title='Risco proposto pela IA'$q$, 'BUSSOLA-IMMUTABLE-FIELD');
select pg_temp.as_user('b5000000-0000-4000-8000-000000000002');
select pg_temp.ok((public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Fato da IA',null,null,'board',null,null,null,null,null,'ai')->>'status') = 'proposed', 'IA nasce proposed');
select pg_temp.ok(position('Fato da IA' in public.eva_bussola_ai_read('b5100000-0000-4000-8000-000000000001')::text) = 0, 'proposto não vai para a IA');

-- Fato active exige fonte; pendência active exige responsável e prazo.
select pg_temp.expect_error(format($q$select public.eva_bussola_confirm('b5100000-0000-4000-8000-000000000001','%s')$q$, (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Fato sem fonte')->>'id')), 'eva_bussola_active_needs_proof');
insert into t_ids values ('pending', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','pending','Pendência sem dono')->>'id')::uuid);
select pg_temp.expect_error(format($q$select public.eva_bussola_confirm('b5100000-0000-4000-8000-000000000001','%s')$q$, (select id from t_ids where k = 'pending')), 'eva_bussola_active_pending_needs_owner');
select public.eva_bussola_confirm('b5100000-0000-4000-8000-000000000001', (select id from t_ids where k = 'pending'), null, 'b5000000-0000-4000-8000-000000000002', ((now() at time zone 'America/Sao_Paulo')::date - 1));
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001',p_overdue=>true)->>'total')::int = 1, 'pendência vencida aparece');
select public.eva_bussola_set_state('b5100000-0000-4000-8000-000000000001', (select id from t_ids where k = 'pending'), 'done');
select pg_temp.ok((public.eva_bussola_list('b5100000-0000-4000-8000-000000000001',p_overdue=>true)->>'total')::int = 0, 'pendência feita sai das vencidas');

-- Substituir marca o anterior.
insert into t_ids values ('new', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','fact','Fato novo vigente',null,'ata 2','board',null,null,null,null,(select id from t_ids where k = 'board'))->>'id')::uuid);
select public.eva_bussola_confirm('b5100000-0000-4000-8000-000000000001', (select id from t_ids where k = 'new'));
select pg_temp.ok((select status = 'superseded' from private.eva_bussola_records where id = (select id from t_ids where k = 'board')), 'anterior vira superseded');
select pg_temp.ok(position('Fato da diretoria' in public.eva_bussola_ai_read('b5100000-0000-4000-8000-000000000001')::text) = 0, 'substituído não vai para a IA');

-- Triagem exige as 5 respostas e o motivo.
insert into t_ids values ('idea', (public.eva_bussola_create('b5100000-0000-4000-8000-000000000001','idea','Porta a porta')->>'id')::uuid);
select pg_temp.expect_error(format($q$select public.eva_bussola_triage('b5100000-0000-4000-8000-000000000001','%s','now','motivo','{"goal":"x"}'::jsonb)$q$, (select id from t_ids where k = 'idea')), 'BUSSOLA-TRIAGE-INCOMPLETE');
select pg_temp.expect_error(format($q$select public.eva_bussola_triage('b5100000-0000-4000-8000-000000000001','%s','now','','{}'::jsonb)$q$, (select id from t_ids where k = 'idea')), 'BUSSOLA-TRIAGE-INVALID');
select pg_temp.ok((public.eva_bussola_triage('b5100000-0000-4000-8000-000000000001', (select id from t_ids where k = 'idea'), 'after_gate', 'Falta CAC', '{"goal":"vidas","gate":"P1","dependency":"CAC","cost":"R$ 5 mil","whyNow":"canal novo"}'::jsonb)->>'state') = 'after_gate', 'triagem grava a saída');

-- Toda escrita fica na trilha.
select pg_temp.ok((select count(*) >= 2 from private.eva_bussola_audit where record_id = (select id from t_ids where k = 'idea')), 'trilha registrada');

select pass('eva_bussola');
select * from finish();
rollback;
