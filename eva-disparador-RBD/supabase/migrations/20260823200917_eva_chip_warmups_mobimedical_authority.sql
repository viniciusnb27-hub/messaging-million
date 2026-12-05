-- Reconcile the explicitly approved legacy EVA chip inventory to MobiMedical.
-- This is an audit/read-model migration only: legacy rows do not become
-- public.devices, so no historical provider endpoint gains a new effect path.
begin;

alter table public.chip_warmups
  add column if not exists empresa_id uuid;

-- Fail closed when the reviewed legacy inventory changes.  New chips must use
-- the future governed registration command rather than piggyback on this one
-- historical reconciliation.
do $$
declare
  v_total_legacy_count integer;
  v_unscoped_legacy_count integer;
  v_private_credential_count integer;
begin
  select count(*) into v_total_legacy_count
  from public.chip_warmups
  where user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid;

  if v_total_legacy_count not in (0, 7) then
    raise exception 'expected exactly 7 reviewed legacy chip rows, found %', v_total_legacy_count
      using errcode = '23514';
  end if;

  select count(*) into v_unscoped_legacy_count
  from public.chip_warmups
  where user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid
    and empresa_id is null;

  if v_total_legacy_count = 7 and v_unscoped_legacy_count not in (0, 7) then
    raise exception 'legacy chip reconciliation is partial: unscoped rows %', v_unscoped_legacy_count
      using errcode = '23514';
  end if;

  select count(*) into v_private_credential_count
  from private.chip_warmup_credentials credential
  join public.chip_warmups warmup on warmup.id = credential.warmup_id
  where warmup.user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid
    and warmup.empresa_id is null;

  if v_private_credential_count <> v_unscoped_legacy_count then
    raise exception 'legacy chip credential count mismatch: chips %, credentials %',
      v_unscoped_legacy_count, v_private_credential_count using errcode = '23514';
  end if;
end;
$$;

update public.chip_warmups
set empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
where user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid
  and empresa_id is null;

do $$
declare
  v_total_legacy_count integer;
  v_mobimedical_legacy_count integer;
begin
  select count(*) into v_total_legacy_count
  from public.chip_warmups
  where user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid;

  select count(*) into v_mobimedical_legacy_count
  from public.chip_warmups
  where user_id = '06d24af6-bdd7-486e-93a8-8911a6851054'::uuid
    and empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid;

  if v_total_legacy_count = 7 and v_mobimedical_legacy_count <> 7 then
    raise exception 'legacy chip reconciliation did not assign all rows to MobiMedical: %',
      v_mobimedical_legacy_count using errcode = '23514';
  end if;
end;
$$;

alter table public.chip_warmups
  add constraint chip_warmups_empresa_id_fkey
  foreign key (empresa_id) references public.crm_empresas(id) on delete restrict;

create index if not exists chip_warmups_empresa_created_idx
  on public.chip_warmups (empresa_id, created_at desc)
  where empresa_id is not null;

-- Browser access is tenant- and capability-scoped and strictly read-only.
-- The legacy "owner" policy and broad platform viewer policy are removed;
-- neither personal ownership nor a global viewer role delegates EVA operation.
drop policy if exists "Users can manage own chip warmups" on public.chip_warmups;
drop policy if exists "Platform viewers can read chip warmups" on public.chip_warmups;
drop policy if exists eva_chip_warmups_integration_read on public.chip_warmups;

revoke all on public.chip_warmups from anon, authenticated;
grant select (id, empresa_id, provider, instance_name, status, created_at)
  on public.chip_warmups to authenticated;
grant all on public.chip_warmups to service_role;

create policy eva_chip_warmups_integration_read
  on public.chip_warmups
  for select
  to authenticated
  using (
    empresa_id is not null
    and private.eva_has_capability(empresa_id, 'integrations.read', auth.uid())
  );

-- The token was already server-copied to private.chip_warmup_credentials.
-- Endpoints are intentionally not browser-readable and all provider actions
-- remain hard-blocked until a separately reviewed Command Bus boundary exists.
alter table public.chip_warmups
  drop column if exists token,
  drop column if exists api_url;

insert into public.eva_event_ledger (
  empresa_id,
  product_id,
  aggregate_type,
  aggregate_id,
  event_type,
  reason_code,
  payload
)
select
  warmup.empresa_id,
  product.id,
  'CHIP_WARMUP',
  warmup.id,
  'chip.warmup.migrated_to_mobimedical_authority',
  'SYSTEM_RECONCILIATION',
  jsonb_build_object(
    'provider', warmup.provider,
    'legacy_status', warmup.status,
    'external_effect', false
  )
from public.chip_warmups warmup
join public.eva_products product on product.code = 'MOBIMEDICAL'
where warmup.empresa_id = '8669ed16-61bf-41e1-a95a-35d27ea2972e'::uuid
  and not exists (
    select 1
    from public.eva_event_ledger ledger
    where ledger.aggregate_type = 'CHIP_WARMUP'
      and ledger.aggregate_id = warmup.id
      and ledger.event_type = 'chip.warmup.migrated_to_mobimedical_authority'
  );

comment on table public.chip_warmups is
  'Tenant-scoped, read-only chip readiness history. Credentials are private and no provider or campaign effect is enabled by this table.';

commit;
