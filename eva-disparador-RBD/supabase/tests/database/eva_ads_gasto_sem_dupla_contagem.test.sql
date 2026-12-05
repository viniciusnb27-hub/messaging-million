-- 20261026742000: gasto manual não soma com o importado do mesmo canal e dia; gasto do Google
-- arredondado por dia. Fixtures sintéticas, desfeitas no rollback.
\set ON_ERROR_STOP on
begin;
create extension if not exists pgtap with schema extensions;
select plan(4);

set local session_replication_role = replica;
insert into public.crm_empresas (id, name, slug, active) values
  ('a5e00000-0000-4000-8000-000000000672', 'Gasto sem dupla contagem', 'gasto-sem-dupla', true);
set local session_replication_role = origin;

insert into public.eva_ads_spend_daily(empresa_id, spend_date, channel, campaign_key, amount_cents, source) values
  ('a5e00000-0000-4000-8000-000000000672', current_date,     'ANUNCIO_META', '',   1000, 'manual'),
  ('a5e00000-0000-4000-8000-000000000672', current_date,     'ANUNCIO_META', 'c1', 4000, 'meta_api'),
  ('a5e00000-0000-4000-8000-000000000672', current_date - 1, 'ANUNCIO_META', '',   700,  'manual'),
  ('a5e00000-0000-4000-8000-000000000672', current_date,     'OUTRO',        '',   300,  'manual');

create function pg_temp.spend_of(p_channel text) returns bigint language sql as $$
  select coalesce(sum((r->>'spend_cents')::bigint), 0)
    from jsonb_array_elements(public.eva_roas_report('a5e00000-0000-4000-8000-000000000672',
                                                    current_date - 1, current_date)->'rows') r
   where r->>'channel' = p_channel
$$;

select is(pg_temp.spend_of('ANUNCIO_META'), 4700::bigint,
  'dia com API ignora o manual (4000); dia só manual continua valendo (700)');
select is(pg_temp.spend_of('OUTRO'), 300::bigint, 'canal sem API mantém o lançamento manual');

insert into public.eva_google_ads_campaign_daily(empresa_id, customer_id, campaign_id, spend_date,
                                                 campaign_name, cost_micros) values
  ('a5e00000-0000-4000-8000-000000000672', '1234567890', '9', current_date,     'C', 12345678),
  ('a5e00000-0000-4000-8000-000000000672', '1234567890', '9', current_date - 1, 'C', 12345678);

select is(
  (public.eva_google_ads_campaigns('a5e00000-0000-4000-8000-000000000672', current_date - 1, current_date)
     #>> '{rows,0,spend_cents}'), '2470',
  'gasto do Google soma o valor arredondado de cada dia (igual ao enviado ao ROAS)');
select is(
  (public.eva_google_ads_campaigns('a5e00000-0000-4000-8000-000000000672', current_date - 1, current_date)
     #>> '{totals,spend_cents}'), '2470', 'total do Google bate com a linha');

select * from finish();
rollback;
