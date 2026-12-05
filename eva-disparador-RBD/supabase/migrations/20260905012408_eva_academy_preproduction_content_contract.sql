-- Forward content projection and completion integrity. No curriculum seed.
-- Existing MAX/threshold recalculation, certification and historical scores are unchanged.
-- Historical scores may be self-declared: revalidation is a separate decision
-- before real certification. This migration does not certify their integrity.
begin;

create or replace function public.eva_academy_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_courses jsonb;
  v_modules jsonb;
  v_lessons jsonb;
  v_enrollments jsonb;
  v_progress jsonb;
  v_certs jsonb;
begin
  if v_actor is null or not private.eva_is_member(p_empresa_id,v_actor) then
    raise exception 'Academy access denied' using errcode='42501';
  end if;

  select coalesce(jsonb_agg(to_jsonb(c) order by c.title),'[]'::jsonb) into v_courses
  from public.eva_academy_courses c
  where c.empresa_id=p_empresa_id and c.status='PUBLISHED';

  select coalesce(jsonb_agg(to_jsonb(m) order by m.course_id,m.sequence,m.title),'[]'::jsonb) into v_modules
  from public.eva_academy_modules m
  join public.eva_academy_courses c on c.id=m.course_id
  where c.empresa_id=p_empresa_id and c.status='PUBLISHED' and m.status='PUBLISHED';

  select coalesce(jsonb_agg(
    jsonb_build_object(
      'id',l.id,'module_id',l.module_id,'lesson_key',l.lesson_key,'title',l.title,
      'lesson_type',l.lesson_type,'sequence',l.sequence,'required',l.required,
      'content_text',case when jsonb_typeof(l.content->'text')='string' then l.content->>'text' else null end
    ) order by m.course_id,m.sequence,l.sequence,l.title
  ),'[]'::jsonb) into v_lessons
  from public.eva_academy_lessons l
  join public.eva_academy_modules m on m.id=l.module_id
  join public.eva_academy_courses c on c.id=m.course_id
  where c.empresa_id=p_empresa_id and c.status='PUBLISHED' and m.status='PUBLISHED' and l.status='PUBLISHED';

  select coalesce(jsonb_agg(to_jsonb(e) order by e.updated_at desc),'[]'::jsonb) into v_enrollments
  from public.eva_academy_enrollments e
  where e.empresa_id=p_empresa_id
    and (e.user_id=v_actor or private.eva_has_capability(p_empresa_id,'org.manage',v_actor));

  select coalesce(jsonb_agg(to_jsonb(p) order by p.updated_at desc),'[]'::jsonb) into v_progress
  from public.eva_academy_lesson_progress p
  join public.eva_academy_enrollments e on e.id=p.enrollment_id
  where e.empresa_id=p_empresa_id
    and (e.user_id=v_actor or private.eva_has_capability(p_empresa_id,'org.manage',v_actor));

  select coalesce(jsonb_agg(to_jsonb(c) order by c.issued_at desc),'[]'::jsonb) into v_certs
  from public.eva_academy_certifications c
  where c.empresa_id=p_empresa_id
    and (c.user_id=v_actor or private.eva_has_capability(p_empresa_id,'org.manage',v_actor));

  return jsonb_build_object(
    'courses',v_courses,
    'modules',v_modules,
    'lessons',v_lessons,
    'enrollments',v_enrollments,
    'progress',v_progress,
    'certifications',v_certs,
    'externalEffects',false,
    'generatedAt',now()
  );
end;
$$;

revoke all on function public.eva_academy_snapshot(uuid) from public,anon;
grant execute on function public.eva_academy_snapshot(uuid) to authenticated;

create or replace function public.eva_academy_complete_lesson(
  p_enrollment_id uuid,p_lesson_id uuid,p_score_bps integer default null,p_evidence jsonb default '{}'::jsonb
) returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_enrollment public.eva_academy_enrollments;
  v_lesson public.eva_academy_lessons;
  v_progress public.eva_academy_lesson_progress;
  v_recalc public.eva_academy_enrollments;
begin
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  if v_actor is null or not private.eva_is_member(v_enrollment.empresa_id,v_actor)
     or (v_enrollment.user_id<>v_actor and not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor)) then
    raise exception 'Lesson progress denied' using errcode='42501';
  end if;
  select l.* into v_lesson from public.eva_academy_lessons l
  join public.eva_academy_modules m on m.id=l.module_id
  join public.eva_academy_courses c on c.id=m.course_id
  where l.id=p_lesson_id and m.course_id=v_enrollment.course_id and l.status='PUBLISHED' and m.status='PUBLISHED' and c.status='PUBLISHED'
    and c.empresa_id=v_enrollment.empresa_id;
  if not found then raise exception 'Lesson not in course' using errcode='22023'; end if;
  if v_enrollment.status='SUSPENDED' then
    raise exception 'Enrollment suspended' using errcode='42501';
  end if;
  -- No assessment contract is installed in this lane. Neither a learner nor a
  -- manager may invent an authoritative score through this completion endpoint.
  if p_score_bps is not null then
    raise exception 'Authoritative assessment required' using errcode='42501';
  end if;
  if v_lesson.lesson_type<>'CONTENT' then
    raise exception 'Versioned assessment unavailable' using errcode='42501';
  end if;
  if jsonb_typeof(v_lesson.content->'text') is distinct from 'string'
     or nullif(btrim(v_lesson.content->>'text'),'') is null then
    raise exception 'Published lesson text unavailable' using errcode='22023';
  end if;
  insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,score_bps,attempts,evidence,completed_at)
  values(p_enrollment_id,p_lesson_id,'COMPLETED',p_score_bps,1,coalesce(p_evidence,'{}'::jsonb),now())
  on conflict(enrollment_id,lesson_id) do update set status='COMPLETED',score_bps=public.eva_academy_lesson_progress.score_bps,
    attempts=public.eva_academy_lesson_progress.attempts+1,evidence=excluded.evidence,completed_at=now(),updated_at=now()
  returning * into v_progress;
  v_recalc:=private.eva_academy_recalculate(p_enrollment_id);
  return jsonb_build_object('progress',to_jsonb(v_progress),'enrollment',to_jsonb(v_recalc),'externalEffects',false);
end;
$$;


revoke all on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb) from public,anon;
grant execute on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb) to authenticated;

commit;
