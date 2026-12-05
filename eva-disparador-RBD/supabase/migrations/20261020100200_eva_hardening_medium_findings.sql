-- Supabase audit 2026-10-17, medium items M2, M5 and M6.
-- M3 (public agent-media bucket) is intentionally NOT changed: the agent's
-- qualification media are sent to WhatsApp leads by their public URL
-- (process-message -> sendAutomaticMedia), so a private bucket would stop them.
begin;

-- M2. profiles.plan (free/pro/enterprise) is account data, not presentation.
-- The "Users can update own profile" policy let a user change it through the
-- API. Same pattern as protect_profile_active and the central_user_id guard:
-- a browser session (JWT role anon/authenticated) cannot set or change it;
-- the server (service_role) and direct database sessions still can.
create or replace function private.eva_guard_profile_plan()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, auth
as $$
begin
  if coalesce(auth.role(), '') not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'UPDATE' and new.plan is not distinct from old.plan then
    return new;
  end if;
  if tg_op = 'INSERT' and new.plan = 'free' then
    return new;
  end if;
  raise exception 'profile_plan_service_role_required' using errcode = '42501';
end;
$$;

revoke all on function private.eva_guard_profile_plan() from public, anon, authenticated;
grant execute on function private.eva_guard_profile_plan() to service_role;

drop trigger if exists eva_guard_profile_plan on public.profiles;
create trigger eva_guard_profile_plan
before insert or update of plan on public.profiles
for each row execute function private.eva_guard_profile_plan();

-- M5. The legacy one-argument crm_start_account_access(uuid) (production only,
-- not in this repository, not called by the app or any Edge Function) opens a
-- read-only view of another user's account without checking that the user
-- belongs to the chosen empresa. The two-argument version with p_empresa_id
-- does check it. Close the legacy path to every API role; the function is kept
-- (compensating, not destructive) so nothing that references it breaks.
do $legacy$
declare
  v_fn regprocedure;
begin
  foreach v_fn in array array_remove(array[
    to_regprocedure('public.crm_start_account_access(uuid)'),
    to_regprocedure('private.crm_start_account_access(uuid)')
  ], null)
  loop
    execute format('revoke all on function %s from public, anon, authenticated', v_fn);
    raise notice 'eva_hardening: closed legacy %', v_fn;
  end loop;
end;
$legacy$;

-- M6. Foreign keys without a covering index on the funnel and finance tables.
-- Only the missing ones are created (production and the repository differ), as
-- plain indexes: these tables are small today, so the lock lasts milliseconds.
do $fk_indexes$
declare
  v_fk record;
  v_name text;
  v_count integer := 0;
begin
  for v_fk in
    select con.conrelid, cls.relname, con.conname,
      array_agg(att.attname order by k.ord) as cols,
      string_agg(quote_ident(att.attname), ', ' order by k.ord) as col_list,
      string_agg(att.attname, '_' order by k.ord) as col_name
    from pg_constraint con
    join pg_class cls on cls.oid = con.conrelid
    join pg_namespace nsp on nsp.oid = cls.relnamespace
    cross join lateral unnest(con.conkey) with ordinality as k(attnum, ord)
    join pg_attribute att on att.attrelid = con.conrelid and att.attnum = k.attnum
    where con.contype = 'f'
      and nsp.nspname = 'public'
      and cls.relname in (
        'crm_leads', 'crm_lead_audit_events', 'crm_campaign_delivery_events',
        'eva_finance_contracts', 'eva_finance_contract_items', 'eva_finance_receivables',
        'eva_finance_payments', 'eva_finance_commissions',
        'agent_message_jobs', 'blast_campaigns'
      )
    group by con.conrelid, cls.relname, con.conname, con.conkey
  loop
    -- Covered when an index starts with exactly the FK columns (any order).
    if exists (
      select 1 from pg_index idx
      where idx.indrelid = v_fk.conrelid
        and idx.indnatts >= array_length(v_fk.cols, 1)
        and (
          select array_agg(a.attname order by a.attname)
          from generate_series(0, array_length(v_fk.cols, 1) - 1) as g(i)
          join pg_attribute a on a.attrelid = idx.indrelid and a.attnum = idx.indkey[g.i]
        ) = (select array_agg(c order by c) from unnest(v_fk.cols) as c)
    ) then
      continue;
    end if;

    v_name := v_fk.relname || '_' || v_fk.col_name || '_fk_idx';
    if length(v_name) > 63 then
      v_name := left(v_fk.relname || '_' || v_fk.col_name, 52) || '_' || left(md5(v_name), 6) || '_idx';
    end if;
    execute format('create index if not exists %I on public.%I (%s)', v_name, v_fk.relname, v_fk.col_list);
    v_count := v_count + 1;
  end loop;

  raise notice 'eva_hardening: % foreign-key indexes created', v_count;
end;
$fk_indexes$;

commit;
