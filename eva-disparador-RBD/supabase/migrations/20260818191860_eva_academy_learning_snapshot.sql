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
      'lesson_type',l.lesson_type,'sequence',l.sequence,'required',l.required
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

commit;
