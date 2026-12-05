insert into public.crm_empresas values ('00000000-0000-4000-8000-000000000001');
insert into public.eva_products(id) values ('00000000-0000-4000-8000-000000000010');
insert into auth.users values ('00000000-0000-4000-8000-000000000002');
insert into public.crm_empresa_members(empresa_id,user_id,role,active)
values ('00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000002','member',true);

insert into public.eva_academy_courses(id,empresa_id,product_id,course_key,title,status,pass_score_bps)
values
  ('00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000010','suspended','Suspended fixture','PUBLISHED',7000),
  ('00000000-0000-4000-8000-000000000013','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000010','revoked','Revoked fixture','PUBLISHED',7000),
  ('00000000-0000-4000-8000-000000000023','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000010','draft-course','Draft course','DRAFT',7000),
  ('00000000-0000-4000-8000-000000000043','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000010','ordinary','Ordinary eligible fixture','PUBLISHED',7000);
insert into public.eva_academy_modules(id,course_id,module_key,title,status)
values
  ('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003','published','Published module','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000014','00000000-0000-4000-8000-000000000013','published','Published revoked module','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000024','00000000-0000-4000-8000-000000000003','draft','Draft module','DRAFT'),
  ('00000000-0000-4000-8000-000000000034','00000000-0000-4000-8000-000000000023','published','Draft course module','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000044','00000000-0000-4000-8000-000000000043','published','Ordinary module','PUBLISHED');
insert into public.eva_academy_lessons(id,module_id,lesson_key,title,lesson_type,content,status)
values
  ('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000004','published','Published lesson','CONTENT','{"text":"Published lesson"}','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000015','00000000-0000-4000-8000-000000000014','published','Published revoked lesson','CONTENT','{"text":"Published revoked lesson"}','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000025','00000000-0000-4000-8000-000000000024','draft','Draft lesson','CONTENT','{"text":"secret draft","answer_key":"must not leak"}','DRAFT'),
  ('00000000-0000-4000-8000-000000000035','00000000-0000-4000-8000-000000000034','published','Draft course lesson','CONTENT','{"text":"must not leak"}','PUBLISHED'),
  ('00000000-0000-4000-8000-000000000045','00000000-0000-4000-8000-000000000044','published','Ordinary lesson','CONTENT','{"text":"Ordinary lesson"}','PUBLISHED');
insert into public.eva_academy_enrollments(id,empresa_id,course_id,user_id,status)
values
  ('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000002','SUSPENDED'),
  ('00000000-0000-4000-8000-000000000016','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000013','00000000-0000-4000-8000-000000000002','PASSED'),
  ('00000000-0000-4000-8000-000000000046','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000043','00000000-0000-4000-8000-000000000002','PASSED');
insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,score_bps,attempts)
values
  ('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005','COMPLETED',9000,1),
  ('00000000-0000-4000-8000-000000000016','00000000-0000-4000-8000-000000000015','COMPLETED',9000,1),
  ('00000000-0000-4000-8000-000000000046','00000000-0000-4000-8000-000000000045','COMPLETED',9000,1);
insert into public.eva_academy_certifications(
  id,empresa_id,course_id,user_id,certification_key,status,score_bps,revoked_at
)
values(
  '00000000-0000-4000-8000-000000000017','00000000-0000-4000-8000-000000000001',
  '00000000-0000-4000-8000-000000000013','00000000-0000-4000-8000-000000000002',
  'revoked:v1','REVOKED',9000,now()
);

select set_config('fixture.actor','00000000-0000-4000-8000-000000000002',false);

do $$
declare
  rec public.eva_academy_enrollments;
  cert_status text;
  cert_score integer;
begin
  rec:=private.eva_academy_recalculate('00000000-0000-4000-8000-000000000006');
  if rec.status<>'SUSPENDED' then raise exception 'suspension was recalculated away'; end if;

  begin
    perform public.eva_academy_issue_certification('00000000-0000-4000-8000-000000000006');
    raise exception 'suspended learner was certified';
  exception when insufficient_privilege then null;
  end;

  begin
    perform public.eva_academy_issue_certification('00000000-0000-4000-8000-000000000016');
    raise exception 'revoked certification was reissued';
  exception when insufficient_privilege then null;
  end;

  perform public.eva_academy_issue_certification('00000000-0000-4000-8000-000000000046');
  select status,score_bps into cert_status, cert_score
  from public.eva_academy_certifications
  where course_id='00000000-0000-4000-8000-000000000043'
    and user_id='00000000-0000-4000-8000-000000000002';
  if cert_status<>'ACTIVE' or cert_score<>9000 then
    raise exception 'eligible certification did not preserve MAX score';
  end if;

  update public.crm_empresa_members set active=false
  where empresa_id='00000000-0000-4000-8000-000000000001'
    and user_id='00000000-0000-4000-8000-000000000002';
  begin
    perform public.eva_academy_issue_certification('00000000-0000-4000-8000-000000000046');
    raise exception 'removed member was allowed to certify';
  exception when insufficient_privilege then null;
  end;
  update public.crm_empresa_members set active=true
  where empresa_id='00000000-0000-4000-8000-000000000001'
    and user_id='00000000-0000-4000-8000-000000000002';

  select status into cert_status
  from public.eva_academy_certifications
  where id='00000000-0000-4000-8000-000000000017';
  if cert_status<>'REVOKED' then raise exception 'revoked certification changed'; end if;
end $$;

set role authenticated;
do $$
begin
  if (select count(*) from public.eva_academy_modules where id='00000000-0000-4000-8000-000000000024')<>0 then
    raise exception 'draft module directly exposed';
  end if;
  if (select count(*) from public.eva_academy_lessons where id='00000000-0000-4000-8000-000000000025')<>0 then
    raise exception 'draft lesson directly exposed';
  end if;
  if (select count(*) from public.eva_academy_courses where id='00000000-0000-4000-8000-000000000023')<>0 then
    raise exception 'draft course directly exposed';
  end if;
  if (select count(*) from public.eva_academy_modules where id='00000000-0000-4000-8000-000000000034')<>0 then
    raise exception 'draft course module directly exposed';
  end if;
  if (select count(*) from public.eva_academy_lessons where id='00000000-0000-4000-8000-000000000035')<>0 then
    raise exception 'draft course lesson directly exposed';
  end if;
  if (select count(*) from public.eva_academy_courses where id='00000000-0000-4000-8000-000000000003')<>1 then
    raise exception 'published course unexpectedly hidden';
  end if;
  if (select count(*) from public.eva_academy_modules where id='00000000-0000-4000-8000-000000000004')<>1 then
    raise exception 'published module unexpectedly hidden';
  end if;
  if (select count(*) from public.eva_academy_lessons where id='00000000-0000-4000-8000-000000000005')<>1 then
    raise exception 'published lesson unexpectedly hidden';
  end if;
end $$;
reset role;
