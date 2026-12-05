begin;

-- The base challenge table is created by the completed-consultation migration.
-- Do not manufacture it here: an absent table after that point is an integrity
-- failure, while the columns below are safe, additive compatibility DDL.
do $$
begin
  if to_regclass('private.eva_patient_first_access_otp_challenges') is null then
    raise exception 'OTP challenge table must exist before delivery columns are reconciled'
      using errcode = '42P01';
  end if;
end;
$$;

alter table private.eva_patient_first_access_otp_challenges
  add column if not exists delivery_outbox_id uuid,
  add column if not exists delivery_claimed_at timestamptz,
  add column if not exists bound_user_id uuid;

commit;
