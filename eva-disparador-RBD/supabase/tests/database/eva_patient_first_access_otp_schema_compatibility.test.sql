begin;

create extension if not exists pgtap with schema extensions;

select plan(4);

select has_table(
  'private',
  'eva_patient_first_access_otp_challenges',
  'the first-access OTP challenge table is private and materialized'
);
select has_column(
  'private',
  'eva_patient_first_access_otp_challenges',
  'delivery_outbox_id',
  'OTP delivery has an idempotent outbox reference'
);
select has_column(
  'private',
  'eva_patient_first_access_otp_challenges',
  'delivery_claimed_at',
  'OTP delivery claims are durably timestamped'
);
select has_column(
  'private',
  'eva_patient_first_access_otp_challenges',
  'bound_user_id',
  'first access retains its server-side account binding'
);

select * from finish();

rollback;
