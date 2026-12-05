-- Synthetic database contract only: no patient, provider, or production data.
-- Funil anônimo do site (20261101500000): só service role grava, só campos sem dado pessoal,
-- valores fora do formato recusados, teto por visita.
begin;
create extension if not exists pgtap with schema extensions;
select extensions.no_plan();

create function pg_temp.as_service() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','{"role":"service_role"}',true);
  perform set_config('request.jwt.claim.role','service_role',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.as_nobody() returns void language plpgsql as $$ begin
  perform set_config('request.jwt.claims','',true);
  perform set_config('request.jwt.claim.role','',true);
  perform set_config('request.jwt.claim.sub','',true);
end; $$;
create function pg_temp.ev(p jsonb default '{}'::jsonb) returns jsonb language sql as $$
  select jsonb_build_object('visit','0f8b6f1e-2a4c-4d3b-9e7f-1a2b3c4d5e6f','event','form_step',
    'path','/pre-cadastro','step','cpf','audience','pessoa','device','mobile',
    'utmSource','meta','fromAdClick',true) || p $$;

select extensions.ok(
  has_function_privilege('service_role','public.eva_site_funnel_record(jsonb)','execute')
  and not has_function_privilege('authenticated','public.eva_site_funnel_record(jsonb)','execute')
  and not has_function_privilege('anon','public.eva_site_funnel_record(jsonb)','execute'),
  'RPC só para service_role');
select extensions.ok(
  not has_table_privilege('anon','private.eva_site_funnel_events','select')
  and not has_table_privilege('authenticated','private.eva_site_funnel_events','select')
  and not has_table_privilege('service_role','private.eva_site_funnel_events','select'),
  'tabela sem acesso direto');

select pg_temp.as_nobody();
select extensions.throws_ok($$ select public.eva_site_funnel_record(pg_temp.ev()) $$,
  '42501', null, 'sem service role: recusado');

select pg_temp.as_service();
select extensions.is(public.eva_site_funnel_record(pg_temp.ev()), '{"recorded": true}'::jsonb,
  'evento válido gravado');
select extensions.is(
  (select count(*)::int from private.eva_site_funnel_events
    where visit_id='0f8b6f1e-2a4c-4d3b-9e7f-1a2b3c4d5e6f' and step='cpf' and from_ad_click),
  1, 'uma linha com a etapa');
select extensions.throws_ok($$ select public.eva_site_funnel_record(pg_temp.ev('{"event":"purchase"}')) $$,
  '22023', null, 'evento fora da lista: recusado');
select extensions.throws_ok($$ select public.eva_site_funnel_record(pg_temp.ev('{"path":"/pre-cadastro?cpf=1"}')) $$,
  '22023', null, 'caminho com query: recusado');
select extensions.throws_ok($$ select public.eva_site_funnel_record(pg_temp.ev('{"visit":"nao-e-uuid"}')) $$,
  '22023', null, 'visita inválida: recusada');
select extensions.throws_ok($$ select public.eva_site_funnel_record(pg_temp.ev('{"fromAdClick":"talvez"}')) $$,
  '22023', null, 'booleano inválido: recusado');

insert into private.eva_site_funnel_events(visit_id, event, path, device)
  select '0f8b6f1e-2a4c-4d3b-9e7f-1a2b3c4d5e6f', 'page_view', '/', 'mobile' from generate_series(1, 299);
select extensions.is(public.eva_site_funnel_record(pg_temp.ev()), '{"recorded": false}'::jsonb,
  'teto de 300 por visita: excedente descartado');

select * from extensions.finish();
rollback;
