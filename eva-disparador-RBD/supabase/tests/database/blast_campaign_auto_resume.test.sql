begin;

create extension if not exists pgtap with schema extensions;

select plan(8);

select has_column('public', 'blast_campaigns', 'pause_code', 'campaigns record why they paused, in a machine-readable code');
select has_function('public', 'eva_blast_resume_after_device_recovery', array['uuid'], 'a chip coming back can resume campaigns paused for lack of chips');
select ok(
  has_function_privilege('service_role', 'public.eva_blast_resume_after_device_recovery(uuid)', 'EXECUTE'),
  'only the server resumes campaigns'
);
select ok(
  not has_function_privilege('authenticated', 'public.eva_blast_resume_after_device_recovery(uuid)', 'EXECUTE'),
  'the browser cannot resume campaigns through this RPC'
);
select ok(
  position('c.pause_code = ''no_healthy_device''' in pg_get_functiondef('public.eva_blast_resume_after_device_recovery(uuid)'::regprocedure)) > 0,
  'only campaigns paused for lack of a healthy chip are resumed'
);
select ok(
  position('b.lifecycle = ''active''' in pg_get_functiondef('public.eva_blast_resume_after_device_recovery(uuid)'::regprocedure)) > 0
  and position('x.released_at is null' in pg_get_functiondef('public.eva_blast_resume_after_device_recovery(uuid)'::regprocedure)) > 0,
  'the recovered chip must be an active binding of the agent and assigned to the campaign company'
);
select ok(
  position('device_not_ready' in pg_get_functiondef('public.eva_blast_resume_after_device_recovery(uuid)'::regprocedure)) > 0,
  'a chip that is not connected or still inside its circuit window resumes nothing'
);
select ok(
  not exists (
    select 1 from public.blast_campaigns
     where status = 'paused' and pause_code is null
       and error_message = 'Nenhum dispositivo saudável está disponível.'
  ),
  'existing pauses for lack of chips were backfilled with the code'
);

select * from finish();

rollback;
