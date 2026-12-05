-- LSX financial sync retries (teste total do financeiro, 2026-10-18).
--
-- 1. One LSX timeout or 5xx left a life UNKNOWN forever: the worker only
--    re-read it, found LSX different and kept it UNKNOWN, so the life's later
--    payment, overdue or month turn never reached LSX. The stuck bindings are
--    the oldest, so they also filled every batch of 25. The worker now applies
--    an UNKNOWN record again (clinic-financial-sync-worker.ts); this migration
--    spaces those retries: each UNKNOWN completion doubles next_attempt_at
--    (1, 2, 4 ... minutes, at most 6 hours), the claim skips a record whose
--    time has not come (a skip does not use a batch slot), and the sixth
--    attempt opens a C-Level data quality issue, resolved when the record is
--    verified or superseded.
-- 2. Courtesy accounts ("Cortesia — equipe interna", 20261019210000) have no
--    contract, and the claim skipped every state without a contract id: a
--    revoked benefit or an inactive collaborator stayed ACTIVE in LSX. The
--    claim now accepts the COURTESY billing mode too.
alter table private.eva_clinic_financial_reconciliations
  add column if not exists attempts integer not null default 0 check (attempts>=0),
  add column if not exists next_attempt_at timestamptz;

create function private.eva_clinic_sync_retry_patch(p_function regprocedure,p_marker text,p_replacement text)
returns void language plpgsql security definer set search_path='' as $$
declare definition text:=pg_catalog.pg_get_functiondef(p_function);
begin
  if (length(definition)-length(replace(definition,p_marker,'')))/length(p_marker)<>1 then
    raise exception 'clinic_sync_retry_definition_mismatch: %',p_function;
  end if;
  execute replace(definition,p_marker,p_replacement);
end; $$;
revoke all on function private.eva_clinic_sync_retry_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_sync_retry_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure,
  $m$select * into q from private.eva_clinic_financial_reconciliations where binding_id=b.id and status in ('READY','CLAIMED','UNKNOWN') for update;$m$,
  $r$select * into q from private.eva_clinic_financial_reconciliations where binding_id=b.id and status in ('READY','CLAIMED','UNKNOWN') for update;
  if q.status='UNKNOWN' and q.next_attempt_at>now() then continue; end if;$r$);
select private.eva_clinic_sync_retry_patch('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure,
  $m$(state->>'contractId' is null and state->>'clinicalAccessReason' is distinct from 'TRIAL_TERMINAL')$m$,
  $r$(state->>'contractId' is null and state->>'clinicalAccessReason' is distinct from 'TRIAL_TERMINAL' and state->>'billingMode' is distinct from 'COURTESY')$r$);
select private.eva_clinic_sync_retry_patch('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)'::regprocedure,
  $m$update private.eva_clinic_financial_reconciliations set status='UNKNOWN',updated_at=now() where id=q.id;$m$,
  $r$update private.eva_clinic_financial_reconciliations set status='UNKNOWN',attempts=attempts+1,
   next_attempt_at=now()+least(interval '1 minute'*power(2,least(attempts,12)),interval '6 hours'),updated_at=now()
   where id=q.id returning * into q;
  if q.attempts>=6 then
   insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
   values(q.empresa_id,q.product_id,'clinic.financial_reconciliation',q.id,'lsx_sync_retrying','ERROR',
    jsonb_build_object('attempts',q.attempts,'financialStatus',q.financial_state->>'financialStatus','nextAttemptAt',q.next_attempt_at))
   on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  end if;$r$);

drop function private.eva_clinic_sync_retry_patch(regprocedure,text,text);

-- The retry issue closes when its record is settled either way.
create function private.eva_clinic_sync_retry_resolve()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
   where entity_type='clinic.financial_reconciliation' and entity_id=new.id
    and issue_code='lsx_sync_retrying' and status='OPEN';
  return new;
end; $$;
revoke all on function private.eva_clinic_sync_retry_resolve() from public,anon,authenticated,service_role;
create trigger trg_eva_clinic_sync_retry_resolve
  after update of status on private.eva_clinic_financial_reconciliations
  for each row when (new.status in ('VERIFIED','SUPERSEDED') and old.status is distinct from new.status)
  execute function private.eva_clinic_sync_retry_resolve();
