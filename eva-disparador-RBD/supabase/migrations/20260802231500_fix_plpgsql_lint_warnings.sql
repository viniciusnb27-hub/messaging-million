begin;

-- Production-only history brought into the repository on 2026-10-23. Production
-- (cuzhggjtfamlhdvbzafj) has this version recorded with these statements in
-- supabase_migrations.schema_migrations. Production already has this version, so
-- this file is never re-applied there; it exists only so a replay from zero
-- (CI db-local) matches production.
-- DML removed: none.

-- Preserve the CNPJ validation contract while avoiding PL/pgSQL's implicit
-- loop-variable shadowing warning.
create or replace function private.crm_is_valid_cnpj(p_value text)
returns boolean
language plpgsql
immutable
strict
set search_path = ''
as $$
declare
  v_digits text := regexp_replace(p_value, E'\\D', '', 'g');
  v_sum integer := 0;
  v_mod integer;
  v_digit_1 integer;
  v_digit_2 integer;
  v_weights_1 integer[] := array[5,4,3,2,9,8,7,6,5,4,3,2];
  v_weights_2 integer[] := array[6,5,4,3,2,9,8,7,6,5,4,3,2];
begin
  if v_digits !~ '^[0-9]{14}$' or v_digits ~ E'^([0-9])\\1{13}$' then
    return false;
  end if;

  for v_index in 1..12 loop
    v_sum := v_sum + substr(v_digits, v_index, 1)::integer * v_weights_1[v_index];
  end loop;
  v_mod := v_sum % 11;
  v_digit_1 := case when v_mod < 2 then 0 else 11 - v_mod end;
  if v_digit_1 <> substr(v_digits, 13, 1)::integer then
    return false;
  end if;

  v_sum := 0;
  for v_index in 1..13 loop
    v_sum := v_sum + substr(v_digits, v_index, 1)::integer * v_weights_2[v_index];
  end loop;
  v_mod := v_sum % 11;
  v_digit_2 := case when v_mod < 2 then 0 else 11 - v_mod end;
  return v_digit_2 = substr(v_digits, 14, 1)::integer;
end;
$$;

revoke all on function private.crm_is_valid_cnpj(text) from public, anon, authenticated;
grant execute on function private.crm_is_valid_cnpj(text) to service_role;

create or replace function public.review_campaign_approval(p_campaign_kind text, p_campaign_id uuid, p_decision text, p_reason text default null)
returns void language plpgsql security definer set search_path = public, private as $$
declare v_empresa_id uuid;
begin
  if p_campaign_kind not in ('whatsapp', 'email') or p_decision not in ('approved', 'rejected', 'revoked') then raise exception 'Invalid approval decision'; end if;
  if p_campaign_kind = 'whatsapp' then select empresa_id into v_empresa_id from public.blast_campaigns where id = p_campaign_id for update;
  else select empresa_id into v_empresa_id from public.email_campaigns where id = p_campaign_id for update; end if;
  if v_empresa_id is null or not private.crm_can_approve_campaign(v_empresa_id) then raise exception 'Campaign approval is not allowed'; end if;
  if p_campaign_kind = 'whatsapp' then update public.blast_campaigns set approval_status = p_decision, approved_at = case when p_decision = 'approved' then now() else null end, approved_by = case when p_decision = 'approved' then auth.uid() else null end where id = p_campaign_id;
  else update public.email_campaigns set approval_status = p_decision, approved_at = case when p_decision = 'approved' then now() else null end, approved_by = case when p_decision = 'approved' then auth.uid() else null end where id = p_campaign_id; end if;
  insert into public.crm_campaign_approvals (empresa_id, campaign_kind, campaign_id, status, reviewed_by, reviewed_at, reason)
  values (v_empresa_id, p_campaign_kind, p_campaign_id, p_decision, auth.uid(), now(), nullif(btrim(p_reason), ''))
  on conflict (empresa_id, campaign_kind, campaign_id) do update set status = excluded.status, reviewed_by = excluded.reviewed_by, reviewed_at = excluded.reviewed_at, reason = excluded.reason, updated_at = now();
end $$;

revoke all on function public.review_campaign_approval(text, uuid, text, text) from public, anon;
grant execute on function public.review_campaign_approval(text, uuid, text, text) to authenticated;

commit;
