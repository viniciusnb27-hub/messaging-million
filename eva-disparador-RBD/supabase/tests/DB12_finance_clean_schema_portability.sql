begin;

select plan(5);

select is(
  (
    select count(*)
    from public.crm_empresas empresa
    where empresa.id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  ),
  0::bigint,
  'clean schema intentionally has no historical Mobi tenant'
);

select is(
  (
    select count(*)
    from public.eva_finance_settings setting
    where setting.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
      and not exists (
        select 1
        from public.crm_empresas empresa
        where empresa.id=setting.empresa_id
      )
  ),
  0::bigint,
  'legacy Mobi settings never bypass the company foreign key'
);

select is(
  (
    select count(*)
    from public.eva_finance_commission_rules rule
    where rule.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
      and not exists (
        select 1
        from public.crm_empresas empresa
        where empresa.id=rule.empresa_id
      )
  ),
  0::bigint,
  'legacy Mobi commission rules are skipped without the historical tenant'
);

select is(
  (
    select count(*)
    from public.eva_finance_offers offer
    where offer.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
      and not exists (
        select 1
        from public.crm_empresas empresa
        where empresa.id=offer.empresa_id
      )
  ),
  0::bigint,
  'legacy Mobi offers are skipped without the historical tenant'
);


select is(
  (
    select count(*)
    from public.eva_finance_audit_events event
    where event.empresa_id='8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
      and event.event_type='mobimedical.legacy_purged'
  ),
  0::bigint,
  'Mobi purge is skipped when the historical tenant is absent'
);

select * from finish();

rollback;
