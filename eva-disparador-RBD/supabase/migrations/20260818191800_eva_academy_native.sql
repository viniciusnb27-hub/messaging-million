-- Native EVA Academy. Same Supabase identity, no external login/handoff in normal flow.
begin;

create table if not exists public.eva_academy_courses (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid references public.crm_empresas(id) on delete cascade,
  product_id uuid references public.eva_products(id) on delete restrict,
  course_key text not null,
  title text not null,
  description text,
  status text not null default 'DRAFT' check(status in ('DRAFT','PUBLISHED','RETIRED')),
  pass_score_bps integer not null default 7000 check(pass_score_bps between 0 and 10000),
  grants_capability text,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(empresa_id,product_id,course_key)
);

create table if not exists public.eva_academy_modules (
  id uuid primary key default gen_random_uuid(),
  course_id uuid not null references public.eva_academy_courses(id) on delete cascade,
  module_key text not null,
  title text not null,
  description text,
  sequence integer not null default 1,
  status text not null default 'DRAFT' check(status in ('DRAFT','PUBLISHED','RETIRED')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(course_id,module_key)
);

create table if not exists public.eva_academy_lessons (
  id uuid primary key default gen_random_uuid(),
  module_id uuid not null references public.eva_academy_modules(id) on delete cascade,
  lesson_key text not null,
  title text not null,
  lesson_type text not null default 'CONTENT' check(lesson_type in ('CONTENT','QUIZ','SIMULATION','CHECKPOINT')),
  content jsonb not null default '{}'::jsonb,
  sequence integer not null default 1,
  required boolean not null default true,
  status text not null default 'DRAFT' check(status in ('DRAFT','PUBLISHED','RETIRED')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(module_id,lesson_key)
);

create table if not exists public.eva_academy_enrollments (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  course_id uuid not null references public.eva_academy_courses(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'ENROLLED' check(status in ('ENROLLED','IN_PROGRESS','PASSED','FAILED','SUSPENDED')),
  progress_bps integer not null default 0 check(progress_bps between 0 and 10000),
  best_score_bps integer,
  enrolled_at timestamptz not null default now(),
  completed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique(course_id,user_id)
);

create table if not exists public.eva_academy_lesson_progress (
  id uuid primary key default gen_random_uuid(),
  enrollment_id uuid not null references public.eva_academy_enrollments(id) on delete cascade,
  lesson_id uuid not null references public.eva_academy_lessons(id) on delete cascade,
  status text not null default 'NOT_STARTED' check(status in ('NOT_STARTED','IN_PROGRESS','COMPLETED','FAILED')),
  score_bps integer,
  attempts integer not null default 0,
  evidence jsonb not null default '{}'::jsonb,
  completed_at timestamptz,
  updated_at timestamptz not null default now(),
  unique(enrollment_id,lesson_id)
);

create table if not exists public.eva_academy_certifications (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  course_id uuid not null references public.eva_academy_courses(id) on delete restrict,
  user_id uuid not null references auth.users(id) on delete cascade,
  certification_key text not null,
  status text not null default 'ACTIVE' check(status in ('ACTIVE','EXPIRED','REVOKED')),
  score_bps integer not null,
  grants_capability text,
  issued_at timestamptz not null default now(),
  expires_at timestamptz,
  revoked_at timestamptz,
  metadata jsonb not null default '{}'::jsonb,
  unique(course_id,user_id,certification_key)
);

insert into public.eva_command_catalog(
  command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect
) values
  ('academy.course.upsert','PEOPLE','ACADEMY_COURSE','CUSTOM','org.manage','HIGH',true,false),
  ('academy.enroll','PEOPLE','ACADEMY_ENROLLMENT','CUSTOM','org.manage','MEDIUM',false,false),
  ('academy.lesson.complete','PEOPLE','ACADEMY_PROGRESS','CUSTOM','org.read','MEDIUM',false,false),
  ('academy.certify','PEOPLE','ACADEMY_CERTIFICATION','CUSTOM','org.manage','HIGH',false,false)
on conflict(command_type) do update set required_capability=excluded.required_capability,risk_class=excluded.risk_class,
  requires_human_approval=excluded.requires_human_approval,external_effect=false,active=true;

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
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  select * into v_course from public.eva_academy_courses where id=v_enrollment.course_id;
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
      when v_required>0 and v_completed>=v_required and coalesce(v_best,0)>=v_course.pass_score_bps then 'PASSED'
      when v_completed>0 then 'IN_PROGRESS'
      else status
    end,
    completed_at=case when v_required>0 and v_completed>=v_required and coalesce(v_best,0)>=v_course.pass_score_bps then coalesce(completed_at,now()) else completed_at end,
    updated_at=now()
  where id=p_enrollment_id returning * into v_enrollment;
  return v_enrollment;
end;
$$;
revoke all on function private.eva_academy_recalculate(uuid) from public,anon,authenticated;

create or replace function public.eva_academy_enroll(p_course_id uuid,p_user_id uuid default auth.uid())
returns jsonb
language plpgsql
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid();
  v_course public.eva_academy_courses;
  v_row public.eva_academy_enrollments;
begin
  if v_actor is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_course from public.eva_academy_courses where id=p_course_id and status='PUBLISHED';
  if not found then raise exception 'Published course not found' using errcode='22023'; end if;
  if p_user_id<>v_actor and (v_course.empresa_id is null or not private.eva_has_capability(v_course.empresa_id,'org.manage',v_actor)) then
    raise exception 'Enrollment management denied' using errcode='42501';
  end if;
  if v_course.empresa_id is not null and not private.eva_is_member(v_course.empresa_id,p_user_id) then
    raise exception 'User is not a company member' using errcode='42501';
  end if;
  insert into public.eva_academy_enrollments(empresa_id,course_id,user_id)
  values(v_course.empresa_id,p_course_id,p_user_id)
  on conflict(course_id,user_id) do update set status=case when public.eva_academy_enrollments.status='SUSPENDED' then 'SUSPENDED' else public.eva_academy_enrollments.status end,updated_at=now()
  returning * into v_row;
  return jsonb_build_object('enrollment',to_jsonb(v_row),'externalEffects',false);
end;
$$;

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
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  if v_actor is null or (v_enrollment.user_id<>v_actor and not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor)) then
    raise exception 'Lesson progress denied' using errcode='42501';
  end if;
  select l.* into v_lesson from public.eva_academy_lessons l
  join public.eva_academy_modules m on m.id=l.module_id
  where l.id=p_lesson_id and m.course_id=v_enrollment.course_id and l.status='PUBLISHED';
  if not found then raise exception 'Lesson not in course' using errcode='22023'; end if;
  if p_score_bps is not null and (p_score_bps<0 or p_score_bps>10000) then raise exception 'Invalid score' using errcode='22023'; end if;
  insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,score_bps,attempts,evidence,completed_at)
  values(p_enrollment_id,p_lesson_id,'COMPLETED',p_score_bps,1,coalesce(p_evidence,'{}'::jsonb),now())
  on conflict(enrollment_id,lesson_id) do update set status='COMPLETED',score_bps=greatest(coalesce(public.eva_academy_lesson_progress.score_bps,0),coalesce(excluded.score_bps,0)),
    attempts=public.eva_academy_lesson_progress.attempts+1,evidence=excluded.evidence,completed_at=now(),updated_at=now()
  returning * into v_progress;
  v_recalc:=private.eva_academy_recalculate(p_enrollment_id);
  return jsonb_build_object('progress',to_jsonb(v_progress),'enrollment',to_jsonb(v_recalc),'externalEffects',false);
end;
$$;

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
begin
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  select * into v_course from public.eva_academy_courses where id=v_enrollment.course_id;
  if v_actor is null or (v_actor<>v_enrollment.user_id and not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor)) then
    raise exception 'Certification denied' using errcode='42501';
  end if;
  v_enrollment:=private.eva_academy_recalculate(p_enrollment_id);
  if v_enrollment.status<>'PASSED' then raise exception 'Course not passed' using errcode='42501'; end if;
  insert into public.eva_academy_certifications(
    empresa_id,course_id,user_id,certification_key,score_bps,grants_capability,metadata
  ) values(
    v_enrollment.empresa_id,v_enrollment.course_id,v_enrollment.user_id,
    v_course.course_key||':v1',coalesce(v_enrollment.best_score_bps,10000),v_course.grants_capability,
    jsonb_build_object('source','EVA_ACADEMY')
  )
  on conflict(course_id,user_id,certification_key) do update set status='ACTIVE',score_bps=excluded.score_bps,grants_capability=excluded.grants_capability,revoked_at=null
  returning * into v_cert;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(v_enrollment.empresa_id,v_course.product_id,'academy.certification',v_cert.id,'academy.certification.issued','BUSINESS_RULE',
    jsonb_build_object('courseKey',v_course.course_key,'userId',v_enrollment.user_id,'grantsCapability',v_course.grants_capability,'externalEffects',false),v_actor);
  return jsonb_build_object('certification',to_jsonb(v_cert),'externalEffects',false);
end;
$$;

create or replace function public.eva_academy_snapshot(p_empresa_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid:=auth.uid(); v_courses jsonb; v_enrollments jsonb; v_certs jsonb;
begin
  if v_actor is null or not private.eva_is_member(p_empresa_id,v_actor) then raise exception 'Academy access denied' using errcode='42501'; end if;
  select coalesce(jsonb_agg(to_jsonb(c) order by c.title),'[]'::jsonb) into v_courses
  from public.eva_academy_courses c where c.empresa_id=p_empresa_id and c.status='PUBLISHED';
  select coalesce(jsonb_agg(to_jsonb(e) order by e.updated_at desc),'[]'::jsonb) into v_enrollments
  from public.eva_academy_enrollments e where e.empresa_id=p_empresa_id and (e.user_id=v_actor or private.eva_has_capability(p_empresa_id,'org.manage',v_actor));
  select coalesce(jsonb_agg(to_jsonb(c) order by c.issued_at desc),'[]'::jsonb) into v_certs
  from public.eva_academy_certifications c where c.empresa_id=p_empresa_id and (c.user_id=v_actor or private.eva_has_capability(p_empresa_id,'org.manage',v_actor));
  return jsonb_build_object('courses',v_courses,'enrollments',v_enrollments,'certifications',v_certs,'externalEffects',false,'generatedAt',now());
end;
$$;

-- Native flow remains same-auth and browser direct writes are denied.
do $$ declare t text; begin
  foreach t in array array['eva_academy_courses','eva_academy_modules','eva_academy_lessons','eva_academy_enrollments','eva_academy_lesson_progress','eva_academy_certifications'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke insert,update,delete on public.%I from authenticated',t);
    execute format('grant select on public.%I to authenticated',t);
  end loop;
end $$;

-- Course content is readable to company members when published; progress is own or management.
drop policy if exists eva_academy_courses_read on public.eva_academy_courses;
create policy eva_academy_courses_read on public.eva_academy_courses for select to authenticated using(status='PUBLISHED' and empresa_id is not null and private.eva_is_member(empresa_id,auth.uid()));
drop policy if exists eva_academy_modules_read on public.eva_academy_modules;
create policy eva_academy_modules_read on public.eva_academy_modules for select to authenticated using(exists(select 1 from public.eva_academy_courses c where c.id=course_id and c.status='PUBLISHED' and private.eva_is_member(c.empresa_id,auth.uid())));
drop policy if exists eva_academy_lessons_read on public.eva_academy_lessons;
create policy eva_academy_lessons_read on public.eva_academy_lessons for select to authenticated using(exists(select 1 from public.eva_academy_modules m join public.eva_academy_courses c on c.id=m.course_id where m.id=module_id and c.status='PUBLISHED' and private.eva_is_member(c.empresa_id,auth.uid())));
drop policy if exists eva_academy_enrollments_read on public.eva_academy_enrollments;
create policy eva_academy_enrollments_read on public.eva_academy_enrollments for select to authenticated using(user_id=auth.uid() or private.eva_has_capability(empresa_id,'org.manage',auth.uid()));
drop policy if exists eva_academy_lesson_progress_read on public.eva_academy_lesson_progress;
create policy eva_academy_lesson_progress_read on public.eva_academy_lesson_progress for select to authenticated using(exists(select 1 from public.eva_academy_enrollments e where e.id=enrollment_id and (e.user_id=auth.uid() or private.eva_has_capability(e.empresa_id,'org.manage',auth.uid()))));
drop policy if exists eva_academy_certifications_read on public.eva_academy_certifications;
create policy eva_academy_certifications_read on public.eva_academy_certifications for select to authenticated using(user_id=auth.uid() or private.eva_has_capability(empresa_id,'org.manage',auth.uid()));

revoke all on function public.eva_academy_enroll(uuid,uuid) from public,anon;
grant execute on function public.eva_academy_enroll(uuid,uuid) to authenticated;
revoke all on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb) from public,anon;
grant execute on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb) to authenticated;
revoke all on function public.eva_academy_issue_certification(uuid) from public,anon;
grant execute on function public.eva_academy_issue_certification(uuid) to authenticated;
revoke all on function public.eva_academy_snapshot(uuid) from public,anon;
grant execute on function public.eva_academy_snapshot(uuid) to authenticated;

commit;
