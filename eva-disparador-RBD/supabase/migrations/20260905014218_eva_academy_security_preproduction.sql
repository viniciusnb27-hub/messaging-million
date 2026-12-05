-- Academy lifecycle and direct-read security hardening.
-- Preserve the historical MAX(score_bps) threshold and all existing scores.
begin;

create or replace function private.eva_academy_recalculate(p_enrollment_id uuid)
returns public.eva_academy_enrollments
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_enrollment public.eva_academy_enrollments;
  v_required integer;
  v_completed integer;
  v_best integer;
  v_course public.eva_academy_courses;
begin
  select * into v_enrollment
  from public.eva_academy_enrollments
  where id=p_enrollment_id
  for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;

  select * into v_course
  from public.eva_academy_courses
  where id=v_enrollment.course_id;

  select count(*) into v_required
  from public.eva_academy_lessons l
  join public.eva_academy_modules m on m.id=l.module_id
  where m.course_id=v_enrollment.course_id and l.required and l.status='PUBLISHED';

  select count(*),max(coalesce(p.score_bps,0)) into v_completed,v_best
  from public.eva_academy_lesson_progress p
  join public.eva_academy_lessons l on l.id=p.lesson_id
  join public.eva_academy_modules m on m.id=l.module_id
  where p.enrollment_id=p_enrollment_id and m.course_id=v_enrollment.course_id and l.required
    and p.status='COMPLETED';

  update public.eva_academy_enrollments set
    progress_bps=case when v_required=0 then 0 else least(10000,round(v_completed*10000.0/v_required)::integer) end,
    best_score_bps=v_best,
    status=case
      when v_enrollment.status='SUSPENDED' then 'SUSPENDED'
      when v_required>0 and v_completed>=v_required and coalesce(v_best,0)>=v_course.pass_score_bps then 'PASSED'
      when v_completed>0 then 'IN_PROGRESS'
      else status
    end,
    completed_at=case
      when v_enrollment.status='SUSPENDED' then completed_at
      when v_required>0 and v_completed>=v_required and coalesce(v_best,0)>=v_course.pass_score_bps then coalesce(completed_at,now())
      else completed_at
    end,
    updated_at=now()
  where id=p_enrollment_id
  returning * into v_enrollment;
  return v_enrollment;
end;
$$;

revoke all on function private.eva_academy_recalculate(uuid) from public,anon,authenticated;

create or replace function public.eva_academy_issue_certification(p_enrollment_id uuid)
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_enrollment public.eva_academy_enrollments;
  v_course public.eva_academy_courses;
  v_cert public.eva_academy_certifications;
  v_existing public.eva_academy_certifications;
  v_certification_key text;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select * into v_enrollment
  from public.eva_academy_enrollments
  where id=p_enrollment_id
  for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  if v_enrollment.status='SUSPENDED' then
    raise exception 'Enrollment suspended' using errcode='42501';
  end if;

  select * into v_course
  from public.eva_academy_courses
  where id=v_enrollment.course_id;
  if not found then raise exception 'Course not found' using errcode='22023'; end if;
  if v_course.status<>'PUBLISHED' then
    raise exception 'Published course required' using errcode='42501';
  end if;
  if not private.eva_is_member(v_enrollment.empresa_id,v_actor) then
    raise exception 'Certification membership denied' using errcode='42501';
  end if;

  v_certification_key:=v_course.course_key||':v1';
  select * into v_existing
  from public.eva_academy_certifications
  where course_id=v_enrollment.course_id
    and user_id=v_enrollment.user_id
    and certification_key=v_certification_key
  for update;
  if found and (v_existing.status='REVOKED' or v_existing.revoked_at is not null) then
    raise exception 'Certification revoked' using errcode='42501';
  end if;

  v_enrollment:=private.eva_academy_recalculate(p_enrollment_id);
  if v_enrollment.status<>'PASSED' then
    raise exception 'Course not passed' using errcode='42501';
  end if;

  if v_course.grants_capability is not null then
    if v_actor=v_enrollment.user_id
       or not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor) then
      raise exception 'Capability-granting certification requires a distinct org manager'
        using errcode='42501';
    end if;
  elsif v_actor<>v_enrollment.user_id
        and not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor) then
    raise exception 'Certification denied' using errcode='42501';
  end if;

  insert into public.eva_academy_certifications(
    empresa_id,course_id,user_id,certification_key,status,score_bps,grants_capability,metadata
  ) values(
    v_enrollment.empresa_id,v_enrollment.course_id,v_enrollment.user_id,
    v_certification_key,'ACTIVE',coalesce(v_enrollment.best_score_bps,10000),
    v_course.grants_capability,
    jsonb_build_object(
      'source','EVA_ACADEMY',
      'issuedBy',v_actor,
      'selfIssued',v_actor=v_enrollment.user_id,
      'capabilityGrant',v_course.grants_capability is not null
    )
  )
  on conflict(course_id,user_id,certification_key) do update set
    status='ACTIVE',
    score_bps=excluded.score_bps,
    grants_capability=excluded.grants_capability,
    revoked_at=null,
    metadata=excluded.metadata
  where public.eva_academy_certifications.status<>'REVOKED'
    and public.eva_academy_certifications.revoked_at is null
  returning * into v_cert;

  if not found then
    raise exception 'Certification revoked' using errcode='42501';
  end if;

  insert into public.eva_event_ledger(
    empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id
  ) values(
    v_enrollment.empresa_id,v_course.product_id,'academy.certification',v_cert.id,
    'academy.certification.issued','BUSINESS_RULE',
    jsonb_build_object(
      'courseKey',v_course.course_key,
      'userId',v_enrollment.user_id,
      'grantsCapability',v_course.grants_capability,
      'issuedBy',v_actor,
      'externalEffects',false
    ),v_actor
  );

  return jsonb_build_object('certification',to_jsonb(v_cert),'externalEffects',false);
end;
$$;

revoke all on function public.eva_academy_issue_certification(uuid) from public,anon;
grant execute on function public.eva_academy_issue_certification(uuid) to authenticated;

alter table public.eva_academy_modules enable row level security;
alter table public.eva_academy_lessons enable row level security;

drop policy if exists eva_academy_modules_read on public.eva_academy_modules;
create policy eva_academy_modules_read on public.eva_academy_modules
for select to authenticated
using (
  status='PUBLISHED'
  and exists(
    select 1
    from public.eva_academy_courses c
    where c.id=course_id
      and c.status='PUBLISHED'
      and private.eva_is_member(c.empresa_id,auth.uid())
  )
);

drop policy if exists eva_academy_lessons_read on public.eva_academy_lessons;
create policy eva_academy_lessons_read on public.eva_academy_lessons
for select to authenticated
using (
  status='PUBLISHED'
  and exists(
    select 1
    from public.eva_academy_modules m
    join public.eva_academy_courses c on c.id=m.course_id
    where m.id=module_id
      and m.status='PUBLISHED'
      and c.status='PUBLISHED'
      and private.eva_is_member(c.empresa_id,auth.uid())
  )
);

commit;
