-- Noite N8: duplicados, custo por venda e custo de IA por dia. Dados sintéticos; sem provedor.
begin;

create extension if not exists pgtap with schema extensions;
select plan(12);

insert into public.crm_empresas (id, name, slug, active) values
  ('a5e00000-0000-4000-8000-000000000080', 'N8 tenant', 'n8-tenant', true)
on conflict (id) do update set active = true;

select has_table('public', 'eva_lead_duplicate_suggestions', 'fila de duplicados existe');
select is((select relrowsecurity from pg_class where oid = 'public.eva_lead_duplicate_suggestions'::regclass),
  true, 'RLS ligada na fila');
select is((select relrowsecurity from pg_class where oid = 'public.eva_cost_settings'::regclass),
  true, 'RLS ligada nas premissas de custo');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.lead_merge_auto'),
  false, 'mescla automática nasce desligada');
select is((select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.llm_teto_custo'),
  false, 'alerta de teto de custo nasce desligado');

insert into auth.users(id,aud,role,email,created_at,updated_at) values
  ('a5e00000-0000-4000-8000-000000000081','authenticated','authenticated','n8.owner@example.invalid',now(),now())
on conflict (id) do nothing;
insert into public.pipelines(id,name,owner_id,empresa_id) values
  ('a5e00000-0000-4000-8000-000000000082','N8','a5e00000-0000-4000-8000-000000000081','a5e00000-0000-4000-8000-000000000080');
insert into public.pipeline_stages(id,pipeline_id,name,empresa_id) values
  ('a5e00000-0000-4000-8000-000000000083','a5e00000-0000-4000-8000-000000000082','Novo','a5e00000-0000-4000-8000-000000000080');
insert into public.crm_leads (id, empresa_id, pipeline_id, stage_id, contact_name, contact_number) values
  ('a5e00000-0000-4000-8000-0000000000a1', 'a5e00000-0000-4000-8000-000000000080', 'a5e00000-0000-4000-8000-000000000082', 'a5e00000-0000-4000-8000-000000000083', 'Lead um', '5511999990001'),
  ('a5e00000-0000-4000-8000-0000000000a2', 'a5e00000-0000-4000-8000-000000000080', 'a5e00000-0000-4000-8000-000000000082', 'a5e00000-0000-4000-8000-000000000083', 'Lead dois', '+55 (11) 99999-0001');

select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
select is((public.eva_lead_duplicates_scan('a5e00000-0000-4000-8000-000000000080') ->> 'newSuggestions')::int,
  1, 'o mesmo telefone gera uma sugestão');
select is((public.eva_lead_duplicates_scan('a5e00000-0000-4000-8000-000000000080') ->> 'newSuggestions')::int,
  0, 'rodar de novo não repete a sugestão');
select is(public.eva_lead_duplicate_merge('a5e00000-0000-4000-8000-000000000080',
    (select id from public.eva_lead_duplicate_suggestions limit 1),
    'a5e00000-0000-4000-8000-0000000000a1') ->> 'reason',
  'merge_disabled', 'mescla recusada com a flag desligada');
select is(jsonb_array_length(public.eva_ai_cost_daily('a5e00000-0000-4000-8000-000000000080', current_date, current_date) -> 'rows'),
  1, 'custo de IA devolve uma linha por dia, mesmo sem uso');
select is(public.eva_ai_cost_cap_check('a5e00000-0000-4000-8000-000000000080') ->> 'reason',
  'cost_cap_disabled', 'checagem do teto não faz nada com a flag desligada');
select is(jsonb_array_length(public.eva_sale_cost_report('a5e00000-0000-4000-8000-000000000080', current_date, current_date, 'agent') -> 'rows'),
  0, 'sem vendas, o relatório de custo vem vazio');
reset role;

select throws_ok(
  $$select public.eva_sale_cost_report('a5e00000-0000-4000-8000-000000000080', current_date, current_date, 'chip')$$,
  '22023', null, 'agrupamento inválido é recusado');

select * from finish();
rollback;
