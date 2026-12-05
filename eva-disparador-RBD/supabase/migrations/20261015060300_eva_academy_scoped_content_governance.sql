-- Academy scoped learning, protected assessment material, and governed publishing.
begin;

alter table public.eva_academy_courses
  add column if not exists business_unit_id uuid references private.eva_business_units(id) on delete restrict,
  add column if not exists content_version integer not null default 1,
  add column if not exists published_at timestamptz,
  add column if not exists published_by uuid references auth.users(id);

alter table public.eva_academy_modules
  add column if not exists content_version integer not null default 1;

alter table public.eva_academy_lessons
  add column if not exists content_version integer not null default 1,
  add column if not exists published_at timestamptz,
  add column if not exists published_by uuid references auth.users(id);

do $$
declare t text;
begin
  foreach t in array array['eva_academy_courses','eva_academy_modules','eva_academy_lessons','eva_academy_enrollments','eva_academy_lesson_progress','eva_academy_certifications'] loop
    execute format('revoke insert,update,delete on public.%I from authenticated',t);
  end loop;
end $$;

create table if not exists private.eva_academy_content_revisions (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  entity_type text not null check(entity_type in ('COURSE','MODULE','LESSON')),
  entity_id uuid not null,
  version integer not null check(version > 0),
  status text not null check(status in ('DRAFT','PUBLISHED','REJECTED')),
  payload jsonb not null,
  created_by uuid not null references auth.users(id),
  reviewed_by uuid references auth.users(id),
  reviewed_at timestamptz,
  review_reason text,
  created_at timestamptz not null default now(),
  unique(entity_type,entity_id,version)
);
alter table private.eva_academy_content_revisions enable row level security;
revoke all on private.eva_academy_content_revisions from public,anon,authenticated;

create or replace function private.eva_academy_is_c_level(p_empresa_id uuid,p_user_id uuid)
returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
  select private.eva_can_access_single_eva_context(p_empresa_id,p_user_id)
    and exists(select 1 from public.user_roles role where role.user_id=p_user_id and role.role::text='c_level');
$$;
revoke all on function private.eva_academy_is_c_level(uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_academy_unit_scope_is_unambiguous(p_empresa_id uuid,p_business_unit_id uuid)
returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
  select exists(select 1 from private.eva_business_units unit
    where unit.id=p_business_unit_id and unit.empresa_id=p_empresa_id and unit.active
      and (unit.source_commercial_team_id is null or (select count(*) from private.eva_business_units mapped
        where mapped.empresa_id=p_empresa_id and mapped.source_commercial_team_id=unit.source_commercial_team_id
          and mapped.active)=1));
$$;
revoke all on function private.eva_academy_unit_scope_is_unambiguous(uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_academy_has_capability(p_empresa_id uuid,p_user_id uuid,p_capability text)
returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
with existing_caps as (
  select unnest(private.eva_effective_capabilities(p_empresa_id,p_user_id)) capability
), academy_role_caps as (
  select 'academy.learn'::text capability where private.eva_is_member(p_empresa_id,p_user_id)
    and exists(select 1 from public.user_roles role where role.user_id=p_user_id
      and role.role::text in ('seller','supervisor','sales_manager','franchise_manager','admin','c_level'))
  union all select 'academy.team.read' where private.eva_is_member(p_empresa_id,p_user_id)
    and private.eva_has_capability(p_empresa_id,'supervision.team.read',p_user_id)
  union all select 'academy.franchise.read' where private.eva_is_member(p_empresa_id,p_user_id)
    and exists(select 1 from public.user_roles role where role.user_id=p_user_id and role.role::text='franchise_manager')
    and private.eva_has_capability(p_empresa_id,'franchise.own.read',p_user_id)
    and exists(select 1 from private.eva_business_units unit where unit.empresa_id=p_empresa_id and unit.active
      and (unit.franchise_owner_user_id=p_user_id or unit.supervisor_user_id=p_user_id))
  union all select 'academy.company.read' where private.eva_academy_is_c_level(p_empresa_id,p_user_id)
  union all select 'academy.content.publish' where private.eva_academy_is_c_level(p_empresa_id,p_user_id)
  union all select 'academy.content.propose' where private.eva_academy_is_c_level(p_empresa_id,p_user_id)
), effective as (
  select capability from existing_caps union select capability from academy_role_caps
), denied as (
  select capability from private.eva_user_capability_overrides where empresa_id=p_empresa_id
    and user_id=p_user_id and effect='deny'
)
select private.eva_can_access_single_eva_context(p_empresa_id,p_user_id)
  and (p_capability=any(array(select capability from effective)) or '*'=any(array(select capability from effective)))
  and p_capability<>all(array(select capability from denied));
$$;
revoke all on function private.eva_academy_has_capability(uuid,uuid,text) from public,anon,authenticated;

drop function if exists private.eva_academy_can_read_progress(uuid,uuid,uuid,uuid,uuid);
drop function if exists private.eva_academy_can_access_course_scope(uuid,uuid,uuid);

create or replace function private.eva_academy_can_access_course_scope(
  p_empresa_id uuid,p_user_id uuid,p_product_id uuid,p_business_unit_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
  select private.eva_can_access_single_eva_context(p_empresa_id,p_user_id)
    and (p_product_id is null or exists(
      select 1 from public.eva_products product
      where product.id=p_product_id and product.status='active' and product.academy_enabled
        and (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.content.publish')
          or exists(select 1 from public.eva_user_product_access access_row
            where access_row.empresa_id=p_empresa_id and access_row.user_id=p_user_id
              and access_row.product_id=product.id and access_row.access_status='enabled'
              and access_row.can_open and access_row.valid_from<=now()
              and (access_row.valid_until is null or access_row.valid_until>=now())))))
    and (
      private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.company.read')
      or (p_business_unit_id is not null and (
        (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.franchise.read')
          and private.eva_business_unit_has_assigned_scope(p_empresa_id,p_user_id,p_business_unit_id)
          and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,p_business_unit_id))
        or exists(select 1 from private.eva_business_units unit
          join public.commercial_teams team on team.id=unit.source_commercial_team_id and team.active
          where unit.id=p_business_unit_id and unit.empresa_id=p_empresa_id and unit.active
            and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,unit.id)
            and (team.supervisor_user_id=p_user_id or exists(select 1 from public.commercial_team_members member
              where member.team_id=team.id and member.seller_user_id=p_user_id and member.active)))
      )));
$$;
revoke all on function private.eva_academy_can_access_course_scope(uuid,uuid,uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_academy_can_read_progress(
  p_empresa_id uuid,p_user_id uuid,p_subject_user_id uuid,p_course_id uuid,p_product_id uuid,p_business_unit_id uuid
) returns boolean language sql stable security definer
set search_path=pg_catalog,public,private
as $$
  select private.eva_academy_can_access_course_scope(p_empresa_id,p_user_id,p_product_id,p_business_unit_id)
    and (p_user_id=p_subject_user_id
      or (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.franchise.read')
        and exists(select 1 from private.eva_business_units unit join public.commercial_team_members member
          on member.team_id=unit.source_commercial_team_id and member.active
          where unit.empresa_id=p_empresa_id and unit.active
            and (p_business_unit_id is null or unit.id=p_business_unit_id)
            and private.eva_business_unit_has_assigned_scope(p_empresa_id,p_user_id,unit.id)
            and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,unit.id)
            and member.seller_user_id=p_subject_user_id))
      or private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.company.read')
      or (private.eva_academy_has_capability(p_empresa_id,p_user_id,'academy.team.read') and exists(
        select 1 from public.commercial_teams team join public.commercial_team_members member
          on member.team_id=team.id and member.active
        where team.empresa_id=p_empresa_id and team.active and team.supervisor_user_id=p_user_id
          and member.seller_user_id=p_subject_user_id
          and (p_business_unit_id is null or exists(select 1 from private.eva_business_units unit
            where unit.id=p_business_unit_id and unit.empresa_id=p_empresa_id
              and unit.source_commercial_team_id=team.id and unit.active
              and private.eva_academy_unit_scope_is_unambiguous(p_empresa_id,unit.id))))));
$$;
revoke all on function private.eva_academy_can_read_progress(uuid,uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated;

create or replace function private.eva_academy_record_command(
  p_empresa_id uuid,p_command_type text,p_aggregate_type text,p_aggregate_id uuid,
  p_idempotency_key text,p_payload jsonb,p_reason_code text,p_actor_user_id uuid
) returns uuid language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare v_catalog public.eva_command_catalog; v_command_id uuid;
begin
  select * into v_catalog from public.eva_command_catalog
    where command_type=p_command_type and active and mutation_mode='CUSTOM' and not external_effect;
  if not found then raise exception 'Academy command catalog mismatch' using errcode='55000'; end if;
  insert into public.eva_commands(empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
    required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
  values(p_empresa_id,p_command_type,p_aggregate_type,p_aggregate_id,p_idempotency_key,coalesce(p_payload,'{}'::jsonb),
    'EXECUTED',v_catalog.required_capability,v_catalog.risk_class,false,false,p_reason_code,
    coalesce(p_payload->'response',jsonb_build_object('completed',true,'externalEffects',false)),
    case when p_command_type='academy.content.review' then (p_payload->>'maker')::uuid else p_actor_user_id end,
    case when p_command_type='academy.content.review' then p_actor_user_id end,
    case when p_command_type='academy.content.review' then now() end)
  on conflict(empresa_id,command_type,idempotency_key) do nothing returning id into v_command_id;
  if v_command_id is null then
    select id into v_command_id from public.eva_commands where empresa_id=p_empresa_id
      and command_type=p_command_type and idempotency_key=p_idempotency_key;
    if v_command_id is null then raise exception 'Academy command audit failed' using errcode='40001'; end if;
    return v_command_id;
  end if;
  if p_command_type='academy.content.review' then
    insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,
      correlation_id,causation_id,actor_user_id)
    values(p_empresa_id,p_aggregate_type,p_aggregate_id,p_command_type||'.executed',p_reason_code,
      jsonb_build_object('commandId',v_command_id,'result',coalesce(p_payload->'response','{}'::jsonb),
        'reviewerUserId',p_actor_user_id,'externalEffects',false),v_command_id,v_command_id,p_actor_user_id);
  else
    perform private.eva_emit_event_for_command(v_command_id,jsonb_build_object('payload',coalesce(p_payload,'{}'::jsonb),'externalEffects',false));
  end if;
  return v_command_id;
end;
$$;
revoke all on function private.eva_academy_record_command(uuid,text,text,uuid,text,jsonb,text,uuid) from public,anon,authenticated;

create or replace function private.eva_academy_lock_idempotency(p_empresa_id uuid,p_command_type text,p_idempotency_key text)
returns void language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
begin
  if nullif(trim(p_idempotency_key),'') is null or length(p_idempotency_key)>200 then
    raise exception 'Valid Academy idempotency key required' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended(p_empresa_id::text||':'||p_command_type||':'||p_idempotency_key,0));
end;
$$;
revoke all on function private.eva_academy_lock_idempotency(uuid,text,text) from public,anon,authenticated;

create or replace function private.eva_academy_command_replay(
  p_empresa_id uuid,p_command_type text,p_idempotency_key text,p_request_hash text
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare v_payload jsonb;
begin
  select payload into v_payload from public.eva_commands where empresa_id=p_empresa_id
    and command_type=p_command_type and idempotency_key=p_idempotency_key;
  if not found then return null; end if;
  if v_payload->>'requestHash' is distinct from p_request_hash then
    raise exception 'Idempotency key already used with a different request' using errcode='22023';
  end if;
  return v_payload->'response';
end;
$$;
revoke all on function private.eva_academy_command_replay(uuid,text,text,text) from public,anon,authenticated;

create or replace function public.eva_academy_snapshot(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_courses jsonb; v_modules jsonb; v_lessons jsonb;
  v_enrollments jsonb; v_progress jsonb; v_certs jsonb; v_pending jsonb:='[]'::jsonb; v_products jsonb:='[]'::jsonb;
begin
  if v_actor is null or not private.eva_can_access_single_eva_context(p_empresa_id,v_actor)
     or (not private.eva_academy_has_capability(p_empresa_id,v_actor,'academy.learn')
       and not private.eva_academy_has_capability(p_empresa_id,v_actor,'academy.content.propose')
       and not private.eva_academy_has_capability(p_empresa_id,v_actor,'academy.content.publish')) then
    raise exception 'Academy access denied' using errcode='42501';
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('id',course.id,'course_key',course.course_key,'title',course.title,'status',course.status,
    'description',course.description,'pass_score_bps',course.pass_score_bps,'grants_capability',course.grants_capability,
    'business_unit_id',course.business_unit_id,'product_id',course.product_id,'content_version',course.content_version) order by course.title),'[]'::jsonb)
  into v_courses from public.eva_academy_courses course where course.empresa_id=p_empresa_id
    and (course.status='PUBLISHED' or (course.status='DRAFT' and private.eva_academy_has_capability(p_empresa_id,v_actor,'academy.content.publish')))
    and private.eva_academy_can_access_course_scope(p_empresa_id,v_actor,course.product_id,course.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',module.id,'course_id',module.course_id,'module_key',module.module_key,
    'title',module.title,'description',module.description,'sequence',module.sequence,'status',module.status) order by course.title,module.sequence),'[]'::jsonb)
  into v_modules from public.eva_academy_modules module join public.eva_academy_courses course on course.id=module.course_id
    where course.empresa_id=p_empresa_id and course.status='PUBLISHED' and module.status='PUBLISHED'
      and private.eva_academy_can_access_course_scope(p_empresa_id,v_actor,course.product_id,course.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',lesson.id,'module_id',lesson.module_id,'lesson_key',lesson.lesson_key,
    'title',lesson.title,'lesson_type',lesson.lesson_type,'sequence',lesson.sequence,'required',lesson.required,
    'content_text',case when lesson.lesson_type='CONTENT' and jsonb_typeof(lesson.content->'text')='string' then lesson.content->>'text' else null end)
    order by course.title,module.sequence,lesson.sequence),'[]'::jsonb)
  into v_lessons from public.eva_academy_lessons lesson
    join public.eva_academy_modules module on module.id=lesson.module_id
    join public.eva_academy_courses course on course.id=module.course_id
    where course.empresa_id=p_empresa_id and course.status='PUBLISHED' and module.status='PUBLISHED'
      and lesson.status='PUBLISHED' and lesson.lesson_type='CONTENT'
      and private.eva_academy_can_access_course_scope(p_empresa_id,v_actor,course.product_id,course.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',enrollment.id,'course_id',enrollment.course_id,
    'user_id',enrollment.user_id,'user_name',(select coalesce(profile.name,profile.email) from public.profiles profile where profile.id=enrollment.user_id),
    'status',enrollment.status,'progress_bps',enrollment.progress_bps,
    'best_score_bps',enrollment.best_score_bps,'completed_at',enrollment.completed_at,
    'enrolled_at',enrollment.enrolled_at,'updated_at',enrollment.updated_at) order by enrollment.updated_at desc),'[]'::jsonb)
  into v_enrollments from public.eva_academy_enrollments enrollment
    join public.eva_academy_courses course on course.id=enrollment.course_id
    where enrollment.empresa_id=p_empresa_id and private.eva_academy_can_read_progress(
      p_empresa_id,v_actor,enrollment.user_id,enrollment.course_id,course.product_id,course.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',progress.id,'enrollment_id',progress.enrollment_id,
    'lesson_id',progress.lesson_id,'status',progress.status,'score_bps',progress.score_bps,
    'attempts',progress.attempts,'completed_at',progress.completed_at) order by progress.updated_at desc),'[]'::jsonb)
  into v_progress from public.eva_academy_lesson_progress progress
    join public.eva_academy_enrollments enrollment on enrollment.id=progress.enrollment_id
    join public.eva_academy_courses course on course.id=enrollment.course_id
    where enrollment.empresa_id=p_empresa_id and private.eva_academy_can_read_progress(
      p_empresa_id,v_actor,enrollment.user_id,enrollment.course_id,course.product_id,course.business_unit_id);
  select coalesce(jsonb_agg(jsonb_build_object('id',cert.id,'course_id',cert.course_id,'user_id',cert.user_id,
    'certification_key',cert.certification_key,'status',cert.status,'score_bps',cert.score_bps,
    'grants_capability',cert.grants_capability,'issued_at',cert.issued_at,'expires_at',cert.expires_at,
    'revoked_at',cert.revoked_at) order by cert.issued_at desc),'[]'::jsonb)
  into v_certs from public.eva_academy_certifications cert join public.eva_academy_courses course on course.id=cert.course_id
    where cert.empresa_id=p_empresa_id and private.eva_academy_can_read_progress(
      p_empresa_id,v_actor,cert.user_id,cert.course_id,course.product_id,course.business_unit_id);
  if private.eva_academy_has_capability(p_empresa_id,v_actor,'academy.content.publish')
     and private.eva_academy_is_c_level(p_empresa_id,v_actor) then
    select coalesce(jsonb_agg(jsonb_build_object('id',product.id,'code',product.code,'name',product.name)
      order by product.name),'[]'::jsonb)
      into v_products from public.eva_products product
      where product.status='active' and product.academy_enabled;
    select coalesce(jsonb_agg(jsonb_build_object('id',revision.id,'entity_type',revision.entity_type,
      'entity_id',revision.entity_id,'version',revision.version,'status',revision.status,
      'created_by',revision.created_by,'created_at',revision.created_at,'payload',revision.payload) order by revision.created_at),'[]'::jsonb)
    into v_pending from private.eva_academy_content_revisions revision
      where revision.empresa_id=p_empresa_id and revision.status='DRAFT';
  end if;
  return jsonb_build_object('courses',v_courses,'modules',v_modules,'lessons',v_lessons,
    'enrollments',v_enrollments,'progress',v_progress,'certifications',v_certs,
    'pendingContent',v_pending,'products',v_products,'externalEffects',false,'generatedAt',now());
end;
$$;
revoke all on function public.eva_academy_snapshot(uuid) from public,anon;
grant execute on function public.eva_academy_snapshot(uuid) to authenticated;

drop function if exists public.eva_academy_enroll(uuid,uuid);
drop function if exists public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb);
create or replace function public.eva_academy_enroll(p_course_id uuid,p_user_id uuid,p_idempotency_key text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare v_actor uuid:=auth.uid(); v_course public.eva_academy_courses; v_enrollment public.eva_academy_enrollments;
  v_hash text; v_replay jsonb;
begin
  if v_actor is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_course from public.eva_academy_courses where id=p_course_id and status='PUBLISHED';
  if not found or v_course.empresa_id is null then raise exception 'Published course not found' using errcode='22023'; end if;
  if not private.eva_can_access_single_eva_context(v_course.empresa_id,v_actor)
     or (p_user_id=v_actor and not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.learn'))
     or not private.eva_academy_can_access_course_scope(v_course.empresa_id,v_actor,v_course.product_id,v_course.business_unit_id)
     or (p_user_id<>v_actor and not private.eva_academy_can_read_progress(
       v_course.empresa_id,v_actor,p_user_id,p_course_id,v_course.product_id,v_course.business_unit_id)) then
    raise exception 'Academy enrollment scope denied' using errcode='42501';
  end if;
  if p_user_id<>v_actor and not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.company.read') then
    raise exception 'Enrollment administration denied' using errcode='42501';
  end if;
  if not private.eva_is_member(v_course.empresa_id,p_user_id) then raise exception 'User is not a company member' using errcode='42501'; end if;
  v_hash:=md5(jsonb_build_array(p_course_id,p_user_id)::text);
  perform private.eva_academy_lock_idempotency(v_course.empresa_id,'academy.enroll',p_idempotency_key);
  v_replay:=private.eva_academy_command_replay(v_course.empresa_id,'academy.enroll',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  insert into public.eva_academy_enrollments(empresa_id,course_id,user_id)
  values(v_course.empresa_id,p_course_id,p_user_id)
  on conflict(course_id,user_id) do update set status=case when public.eva_academy_enrollments.status='SUSPENDED'
    then 'SUSPENDED' else public.eva_academy_enrollments.status end,updated_at=now()
  returning * into v_enrollment;
  perform private.eva_academy_record_command(v_course.empresa_id,'academy.enroll','ACADEMY_ENROLLMENT',
    v_enrollment.id,p_idempotency_key,
    jsonb_build_object('courseId',v_course.id,'userId',p_user_id,'enrollmentId',v_enrollment.id,'requestHash',v_hash,
      'response',jsonb_build_object('enrollment',to_jsonb(v_enrollment),'externalEffects',false)),'USER_REQUEST',v_actor);
  return jsonb_build_object('enrollment',to_jsonb(v_enrollment),'externalEffects',false);
end;
$$;

create or replace function public.eva_academy_complete_lesson(
  p_enrollment_id uuid,p_lesson_id uuid,p_score_bps integer,p_evidence jsonb,p_idempotency_key text
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_enrollment public.eva_academy_enrollments;
  v_course public.eva_academy_courses; v_lesson public.eva_academy_lessons;
  v_progress public.eva_academy_lesson_progress; v_recalc public.eva_academy_enrollments;
  v_hash text; v_replay jsonb;
begin
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  select * into v_course from public.eva_academy_courses where id=v_enrollment.course_id;
  if v_actor is null or not private.eva_is_member(v_enrollment.empresa_id,v_actor)
     or v_enrollment.user_id<>v_actor
     or not private.eva_academy_can_access_course_scope(v_course.empresa_id,v_actor,v_course.product_id,v_course.business_unit_id) then
    raise exception 'Lesson progress scope denied' using errcode='42501';
  end if;
  if v_enrollment.status='SUSPENDED' then raise exception 'Enrollment suspended' using errcode='42501'; end if;
  v_hash:=md5(jsonb_build_array(p_enrollment_id,p_lesson_id,p_score_bps,coalesce(p_evidence,'{}'::jsonb))::text);
  perform private.eva_academy_lock_idempotency(v_enrollment.empresa_id,'academy.lesson.complete',p_idempotency_key);
  v_replay:=private.eva_academy_command_replay(v_enrollment.empresa_id,'academy.lesson.complete',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  select lesson.* into v_lesson from public.eva_academy_lessons lesson
    join public.eva_academy_modules module on module.id=lesson.module_id
  where lesson.id=p_lesson_id and module.course_id=v_enrollment.course_id
    and lesson.status='PUBLISHED' and module.status='PUBLISHED'
    and v_course.status='PUBLISHED' and v_course.empresa_id=v_enrollment.empresa_id;
  if not found then raise exception 'Published lesson not in course' using errcode='22023'; end if;
  if p_score_bps is not null then raise exception 'Client supplied scores are not authoritative' using errcode='42501'; end if;
  if v_lesson.lesson_type<>'CONTENT' then raise exception 'Assessment is not available' using errcode='42501'; end if;
  if jsonb_typeof(v_lesson.content->'text') is distinct from 'string'
     or nullif(btrim(v_lesson.content->>'text'),'') is null then raise exception 'Published lesson text unavailable' using errcode='22023'; end if;
  insert into public.eva_academy_lesson_progress(enrollment_id,lesson_id,status,attempts,evidence,completed_at)
  values(p_enrollment_id,p_lesson_id,'COMPLETED',1,coalesce(p_evidence,'{}'::jsonb),now())
  on conflict(enrollment_id,lesson_id) do update set status='COMPLETED',attempts=public.eva_academy_lesson_progress.attempts+1,
    evidence=excluded.evidence,completed_at=now(),updated_at=now() returning * into v_progress;
  v_recalc:=private.eva_academy_recalculate(p_enrollment_id);
  perform private.eva_academy_record_command(v_enrollment.empresa_id,'academy.lesson.complete','ACADEMY_PROGRESS',
    v_progress.id,p_idempotency_key,
    jsonb_build_object('enrollmentId',v_enrollment.id,'lessonId',v_lesson.id,'progressId',v_progress.id,
      'attempt',v_progress.attempts,'requestHash',v_hash,
      'response',jsonb_build_object('progress',to_jsonb(v_progress),'enrollment',to_jsonb(v_recalc),'externalEffects',false)),'USER_REQUEST',v_actor);
  return jsonb_build_object('progress',to_jsonb(v_progress),'enrollment',to_jsonb(v_recalc),'externalEffects',false);
end;
$$;
revoke all on function public.eva_academy_enroll(uuid,uuid,text) from public,anon;
revoke all on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb,text) from public,anon;
grant execute on function public.eva_academy_enroll(uuid,uuid,text) to authenticated;
grant execute on function public.eva_academy_complete_lesson(uuid,uuid,integer,jsonb,text) to authenticated;

create or replace function public.eva_academy_course_propose(
  p_empresa_id uuid,p_course_id uuid,p_course_key text,p_title text,p_description text,
  p_product_id uuid,p_business_unit_id uuid,p_pass_score_bps integer,p_grants_capability text,p_idempotency_key text
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_course public.eva_academy_courses;
  v_id uuid:=coalesce(p_course_id,gen_random_uuid()); v_version integer; v_empresa uuid:=p_empresa_id; v_revision_id uuid;
  v_hash text; v_replay jsonb;
begin
  if v_actor is null or nullif(trim(p_course_key),'') is null or nullif(trim(p_title),'') is null
     or p_pass_score_bps not between 0 and 10000 then
    raise exception 'Invalid Academy course proposal' using errcode='22023';
  end if;
  if p_course_id is not null then
    select empresa_id into v_empresa from public.eva_academy_courses where id=p_course_id;
  elsif p_business_unit_id is not null then
    select empresa_id into v_empresa from private.eva_business_units where id=p_business_unit_id and active;
  end if;
  if v_empresa is distinct from p_empresa_id then
    raise exception 'Academy course company context mismatch' using errcode='42501';
  end if;
  if v_empresa is null or not private.eva_can_access_single_eva_context(v_empresa,v_actor)
     or not private.eva_academy_has_capability(v_empresa,v_actor,'academy.content.propose') then
    raise exception 'Academy content proposal capability required' using errcode='42501';
  end if;
  if p_course_id is null and (p_business_unit_id is null or (
       not private.eva_business_unit_has_assigned_scope(v_empresa,v_actor,p_business_unit_id)
       and not private.eva_academy_has_capability(v_empresa,v_actor,'academy.content.publish'))) then
    if p_business_unit_id is not null or not private.eva_academy_is_c_level(v_empresa,v_actor) then
      raise exception 'New course requires assigned business-unit scope or C-Level global authority' using errcode='42501';
    end if;
  end if;
  if p_business_unit_id is null and not private.eva_academy_is_c_level(v_empresa,v_actor) then
    raise exception 'Only C-Level can create a global course' using errcode='42501';
  end if;
  if p_business_unit_id is not null
     and not private.eva_academy_unit_scope_is_unambiguous(v_empresa,p_business_unit_id) then
    raise exception 'Course business-unit mapping is ambiguous or inactive' using errcode='42501';
  end if;
  v_hash:=md5(jsonb_build_array(p_empresa_id,p_course_id,p_course_key,p_title,p_description,p_product_id,
    p_business_unit_id,p_pass_score_bps,p_grants_capability)::text);
  perform private.eva_academy_lock_idempotency(v_empresa,'academy.course.propose',p_idempotency_key);
  v_replay:=private.eva_academy_command_replay(v_empresa,'academy.course.propose',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  select * into v_course from public.eva_academy_courses where id=p_course_id for update;
  if p_course_id is not null and not found then raise exception 'Academy course not found' using errcode='22023'; end if;
  if v_course.id is not null then
    if v_course.empresa_id<>v_empresa or v_course.status='PUBLISHED' then
      raise exception 'Published course requires a new course-version flow' using errcode='42501';
    end if;
    if p_business_unit_id is distinct from v_course.business_unit_id then
      raise exception 'Course business-unit reassignment is not permitted' using errcode='42501';
    end if;
    if v_course.business_unit_id is not null
       and not private.eva_business_unit_has_assigned_scope(v_empresa,v_actor,v_course.business_unit_id)
       and not private.eva_academy_has_capability(v_empresa,v_actor,'academy.content.publish') then
      raise exception 'Academy course scope denied' using errcode='42501';
    end if;
    if exists(select 1 from private.eva_academy_content_revisions revision
      where revision.entity_type='COURSE' and revision.entity_id=v_course.id and revision.status='DRAFT') then
      raise exception 'Course already has a pending content review' using errcode='55000';
    end if;
    v_version:=v_course.content_version+1;
    update public.eva_academy_courses set course_key=trim(p_course_key),title=trim(p_title),description=p_description,
      product_id=p_product_id,business_unit_id=p_business_unit_id,pass_score_bps=p_pass_score_bps,
      grants_capability=p_grants_capability,status='DRAFT',content_version=v_version,updated_by=v_actor,updated_at=now()
    where id=v_course.id returning * into v_course;
  else
    if not private.eva_can_access_single_eva_context(v_empresa,v_actor)
       or not private.eva_academy_has_capability(v_empresa,v_actor,'academy.content.propose') then
      raise exception 'Academy content proposal capability required' using errcode='42501';
    end if;
    insert into public.eva_academy_courses(id,empresa_id,product_id,business_unit_id,course_key,title,description,pass_score_bps,grants_capability,created_by,updated_by)
    values(v_id,v_empresa,p_product_id,p_business_unit_id,trim(p_course_key),trim(p_title),p_description,p_pass_score_bps,p_grants_capability,v_actor,v_actor)
    returning * into v_course;
    v_version:=v_course.content_version;
  end if;
  if not private.eva_can_access_single_eva_context(v_course.empresa_id,v_actor)
     or not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.content.propose') then
    raise exception 'Academy content proposal capability required' using errcode='42501';
  end if;
  insert into private.eva_academy_content_revisions(empresa_id,entity_type,entity_id,version,status,payload,created_by)
  values(v_empresa,'COURSE',v_course.id,v_version,'DRAFT',jsonb_build_object(
    'courseKey',v_course.course_key,'title',v_course.title,'description',v_course.description,
    'productId',v_course.product_id,'businessUnitId',v_course.business_unit_id,
    'passScoreBps',v_course.pass_score_bps,'grantsCapability',v_course.grants_capability
  ),v_actor) returning id into v_revision_id;
  perform private.eva_academy_record_command(v_empresa,'academy.course.propose','ACADEMY_COURSE',v_course.id,
    p_idempotency_key,jsonb_build_object('revisionId',v_revision_id,'version',v_version,'requestHash',v_hash,
      'response',jsonb_build_object('courseId',v_course.id,'version',v_version,'status','DRAFT','externalEffects',false)), 'USER_REQUEST',v_actor);
  return jsonb_build_object('courseId',v_course.id,'version',v_version,'status','DRAFT','externalEffects',false);
end;
$$;

create or replace function public.eva_academy_lesson_propose(
  p_lesson_id uuid,p_module_id uuid,p_lesson_key text,p_title text,p_lesson_type text,
  p_content jsonb,p_sequence integer,p_required boolean,p_idempotency_key text
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_course public.eva_academy_courses;
  v_lesson public.eva_academy_lessons; v_version integer; v_revision_id uuid; v_hash text; v_replay jsonb;
begin
  if v_actor is null or p_lesson_type not in ('CONTENT','QUIZ','SIMULATION','CHECKPOINT')
     or nullif(trim(p_lesson_key),'') is null or nullif(trim(p_title),'') is null
     or p_sequence<1 or jsonb_typeof(coalesce(p_content,'{}'::jsonb))<>'object' then
    raise exception 'Invalid Academy lesson proposal' using errcode='22023';
  end if;
  select c.* into v_course from public.eva_academy_modules m join public.eva_academy_courses c on c.id=m.course_id
  where m.id=p_module_id and m.status<>'RETIRED' for update of c;
  if not found or not private.eva_can_access_single_eva_context(v_course.empresa_id,v_actor)
     or not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.content.propose') then
    raise exception 'Academy lesson proposal scope denied' using errcode='42501';
  end if;
  if v_course.business_unit_id is not null
     and not private.eva_business_unit_has_assigned_scope(v_course.empresa_id,v_actor,v_course.business_unit_id)
     and not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.company.read') then
    raise exception 'Academy lesson business-unit scope denied' using errcode='42501';
  end if;
  v_hash:=md5(jsonb_build_array(p_lesson_id,p_module_id,p_lesson_key,p_title,p_lesson_type,p_content,p_sequence,p_required)::text);
  perform private.eva_academy_lock_idempotency(v_course.empresa_id,'academy.lesson.propose',p_idempotency_key);
  v_replay:=private.eva_academy_command_replay(v_course.empresa_id,'academy.lesson.propose',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  select * into v_lesson from public.eva_academy_lessons where id=p_lesson_id for update;
  if p_lesson_id is not null and not found then raise exception 'Academy lesson not found' using errcode='22023'; end if;
  if v_lesson.id is null then
    insert into public.eva_academy_lessons(module_id,lesson_key,title,lesson_type,content,sequence,required)
    values(p_module_id,trim(p_lesson_key),trim(p_title),p_lesson_type,coalesce(p_content,'{}'::jsonb),p_sequence,p_required)
    returning * into v_lesson;
    v_version:=1;
  else
    if v_lesson.module_id<>p_module_id or v_lesson.status='PUBLISHED'
       or exists(select 1 from private.eva_academy_content_revisions revision
         where revision.entity_type='LESSON' and revision.entity_id=v_lesson.id
           and revision.status='DRAFT') then
      raise exception 'Published lesson requires a new lesson-version flow' using errcode='42501';
    end if;
    update public.eva_academy_lessons set lesson_key=trim(p_lesson_key),title=trim(p_title),lesson_type=p_lesson_type,
      content=coalesce(p_content,'{}'::jsonb),sequence=p_sequence,required=p_required,status='DRAFT',
      content_version=content_version+1,updated_at=now() where id=v_lesson.id returning * into v_lesson;
    v_version:=v_lesson.content_version;
  end if;
  insert into private.eva_academy_content_revisions(empresa_id,entity_type,entity_id,version,status,payload,created_by)
  values(v_course.empresa_id,'LESSON',v_lesson.id,v_version,'DRAFT',jsonb_build_object(
    'moduleId',p_module_id,'lessonKey',v_lesson.lesson_key,'title',v_lesson.title,
    'lessonType',v_lesson.lesson_type,'content',v_lesson.content,'sequence',v_lesson.sequence,'required',v_lesson.required
  ),v_actor) returning id into v_revision_id;
  perform private.eva_academy_record_command(v_course.empresa_id,'academy.lesson.propose','ACADEMY_LESSON',v_lesson.id,
    p_idempotency_key,jsonb_build_object('revisionId',v_revision_id,'version',v_version,'requestHash',v_hash,
      'response',jsonb_build_object('lessonId',v_lesson.id,'version',v_version,'status','DRAFT','externalEffects',false)),'USER_REQUEST',v_actor);
  return jsonb_build_object('lessonId',v_lesson.id,'version',v_version,'status','DRAFT','externalEffects',false);
end;
$$;

create or replace function public.eva_academy_module_propose(
  p_module_id uuid,p_course_id uuid,p_module_key text,p_title text,p_description text,p_sequence integer,p_idempotency_key text
) returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_course public.eva_academy_courses; v_module public.eva_academy_modules;
  v_id uuid:=coalesce(p_module_id,gen_random_uuid()); v_version integer; v_revision_id uuid; v_hash text; v_replay jsonb;
begin
  if v_actor is null or nullif(trim(p_module_key),'') is null or nullif(trim(p_title),'') is null or p_sequence<1 then
    raise exception 'Invalid Academy module proposal' using errcode='22023';
  end if;
  select * into v_course from public.eva_academy_courses where id=p_course_id for update;
  if not found or v_course.status<>'PUBLISHED' or not private.eva_can_access_single_eva_context(v_course.empresa_id,v_actor)
     or not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.content.propose')
     or (v_course.business_unit_id is not null and not private.eva_business_unit_has_assigned_scope(v_course.empresa_id,v_actor,v_course.business_unit_id)
       and not private.eva_academy_has_capability(v_course.empresa_id,v_actor,'academy.content.publish')) then
    raise exception 'Academy module proposal scope denied' using errcode='42501';
  end if;
  v_hash:=md5(jsonb_build_array(p_module_id,p_course_id,p_module_key,p_title,p_description,p_sequence)::text);
  perform private.eva_academy_lock_idempotency(v_course.empresa_id,'academy.module.propose',p_idempotency_key);
  v_replay:=private.eva_academy_command_replay(v_course.empresa_id,'academy.module.propose',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  select * into v_module from public.eva_academy_modules where id=p_module_id for update;
  if p_module_id is not null and not found then raise exception 'Academy module not found' using errcode='22023'; end if;
  if v_module.id is null then
    insert into public.eva_academy_modules(id,course_id,module_key,title,description,sequence)
    values(v_id,p_course_id,trim(p_module_key),trim(p_title),p_description,p_sequence) returning * into v_module;
    v_version:=v_module.content_version;
  else
    if v_module.course_id<>p_course_id or v_module.status='PUBLISHED'
       or exists(select 1 from private.eva_academy_content_revisions revision where revision.entity_type='MODULE'
         and revision.entity_id=v_module.id and revision.status='DRAFT') then
      raise exception 'Published module requires a new module-version flow' using errcode='42501';
    end if;
    update public.eva_academy_modules set module_key=trim(p_module_key),title=trim(p_title),description=p_description,
      sequence=p_sequence,status='DRAFT',content_version=content_version+1,updated_at=now()
    where id=v_module.id returning * into v_module;
    v_version:=v_module.content_version;
  end if;
  insert into private.eva_academy_content_revisions(empresa_id,entity_type,entity_id,version,status,payload,created_by)
  values(v_course.empresa_id,'MODULE',v_module.id,v_version,'DRAFT',jsonb_build_object(
    'courseId',p_course_id,'moduleKey',v_module.module_key,'title',v_module.title,
    'description',v_module.description,'sequence',v_module.sequence
  ),v_actor) returning id into v_revision_id;
  perform private.eva_academy_record_command(v_course.empresa_id,'academy.module.propose','ACADEMY_MODULE',v_module.id,
    p_idempotency_key,jsonb_build_object('revisionId',v_revision_id,'version',v_version,'requestHash',v_hash,
      'response',jsonb_build_object('moduleId',v_module.id,'version',v_version,'status','DRAFT','externalEffects',false)),'USER_REQUEST',v_actor);
  return jsonb_build_object('moduleId',v_module.id,'version',v_version,'status','DRAFT','externalEffects',false);
end;
$$;

drop function if exists public.eva_academy_issue_certification(uuid);
create function public.eva_academy_issue_certification(p_enrollment_id uuid,p_idempotency_key text)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_enrollment public.eva_academy_enrollments;
  v_course public.eva_academy_courses; v_cert public.eva_academy_certifications;
  v_existing public.eva_academy_certifications; v_certification_key text;
  v_hash text; v_replay jsonb; v_response jsonb;
begin
  if v_actor is null then raise exception 'Authentication required' using errcode='42501'; end if;
  select * into v_enrollment from public.eva_academy_enrollments where id=p_enrollment_id for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;
  if v_enrollment.status='SUSPENDED' then raise exception 'Enrollment suspended' using errcode='42501'; end if;
  select * into v_course from public.eva_academy_courses where id=v_enrollment.course_id;
  if not found or v_course.status<>'PUBLISHED' then raise exception 'Published course required' using errcode='42501'; end if;
  if not private.eva_is_member(v_enrollment.empresa_id,v_actor) then
    raise exception 'Certification membership denied' using errcode='42501';
  end if;
  if not private.eva_academy_can_access_course_scope(
       v_course.empresa_id,v_actor,v_course.product_id,v_course.business_unit_id)
     or (v_actor<>v_enrollment.user_id and not private.eva_academy_can_read_progress(
       v_course.empresa_id,v_actor,v_enrollment.user_id,v_course.id,v_course.product_id,v_course.business_unit_id)) then
    raise exception 'Academy certification scope denied' using errcode='42501';
  end if;
  perform private.eva_academy_lock_idempotency(v_enrollment.empresa_id,'academy.certify',p_idempotency_key);
  v_hash:=md5(jsonb_build_array(p_enrollment_id,v_actor)::text);
  v_replay:=private.eva_academy_command_replay(v_enrollment.empresa_id,'academy.certify',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;

  v_certification_key:=v_course.course_key||':v1';
  select * into v_existing from public.eva_academy_certifications
  where course_id=v_enrollment.course_id and user_id=v_enrollment.user_id
    and certification_key=v_certification_key for update;
  if found and (v_existing.status='REVOKED' or v_existing.revoked_at is not null) then
    raise exception 'Certification revoked' using errcode='42501';
  end if;
  v_enrollment:=private.eva_academy_recalculate(p_enrollment_id);
  if v_enrollment.status<>'PASSED' then raise exception 'Course not passed' using errcode='42501'; end if;
  if v_course.grants_capability is not null then
    if v_actor=v_enrollment.user_id
       or not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor) then
      raise exception 'Capability-granting certification requires a distinct org manager' using errcode='42501';
    end if;
  elsif v_actor<>v_enrollment.user_id
        and not private.eva_has_capability(v_enrollment.empresa_id,'org.manage',v_actor) then
    raise exception 'Certification denied' using errcode='42501';
  end if;
  insert into public.eva_academy_certifications(
    empresa_id,course_id,user_id,certification_key,status,score_bps,grants_capability,metadata
  ) values(
    v_enrollment.empresa_id,v_enrollment.course_id,v_enrollment.user_id,
    v_certification_key,'ACTIVE',coalesce(v_enrollment.best_score_bps,10000),v_course.grants_capability,
    jsonb_build_object('source','EVA_ACADEMY','issuedBy',v_actor,'selfIssued',v_actor=v_enrollment.user_id,
      'capabilityGrant',v_course.grants_capability is not null)
  )
  on conflict(course_id,user_id,certification_key) do update set
    status='ACTIVE',score_bps=excluded.score_bps,grants_capability=excluded.grants_capability,
    revoked_at=null,metadata=excluded.metadata
  where public.eva_academy_certifications.status<>'REVOKED'
    and public.eva_academy_certifications.revoked_at is null returning * into v_cert;
  if not found then raise exception 'Certification revoked' using errcode='42501'; end if;
  v_response:=jsonb_build_object('certification',to_jsonb(v_cert),'externalEffects',false);
  perform private.eva_academy_record_command(v_enrollment.empresa_id,'academy.certify','ACADEMY_CERTIFICATION',
    v_cert.id,p_idempotency_key,jsonb_build_object('enrollmentId',v_enrollment.id,
      'certificationId',v_cert.id,'userId',v_enrollment.user_id,'requestHash',v_hash,
      'response',v_response),'BUSINESS_RULE',v_actor);
  return v_response;
end;
$$;

drop function if exists public.eva_academy_content_review(uuid,text,text);
create function public.eva_academy_content_review(
  p_revision_id uuid,p_decision text,p_reason text,p_idempotency_key text
)
returns jsonb language plpgsql security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_actor uuid:=auth.uid(); v_revision private.eva_academy_content_revisions;
  v_course public.eva_academy_courses; v_module public.eva_academy_modules; v_lesson public.eva_academy_lessons;
  v_hash text; v_replay jsonb; v_response jsonb;
begin
  if v_actor is null or p_decision is null or p_decision not in ('PUBLISH','REJECT')
     or nullif(trim(p_reason),'') is null then
    raise exception 'Valid Academy content review required' using errcode='22023';
  end if;
  select * into v_revision from private.eva_academy_content_revisions where id=p_revision_id for update;
  if not found or not private.eva_can_access_single_eva_context(v_revision.empresa_id,v_actor)
     or not private.eva_academy_has_capability(v_revision.empresa_id,v_actor,'academy.content.publish')
     or not private.eva_academy_is_c_level(v_revision.empresa_id,v_actor) then
    raise exception 'C-Level Academy content publishing capability required' using errcode='42501';
  end if;
  perform private.eva_academy_lock_idempotency(v_revision.empresa_id,'academy.content.review',p_idempotency_key);
  v_hash:=md5(jsonb_build_array(p_revision_id,p_decision,btrim(p_reason),v_actor)::text);
  v_replay:=private.eva_academy_command_replay(v_revision.empresa_id,'academy.content.review',p_idempotency_key,v_hash);
  if v_replay is not null then return v_replay; end if;
  if v_revision.status<>'DRAFT' then
    raise exception 'Academy content revision already reviewed' using errcode='55000';
  end if;
  if v_revision.created_by=v_actor then
    raise exception 'Academy author cannot approve or reject their own revision' using errcode='42501';
  end if;
  if v_revision.entity_type='COURSE' then
    if not exists(select 1 from public.eva_academy_courses course where course.id=v_revision.entity_id
      and course.empresa_id=v_revision.empresa_id and course.content_version=v_revision.version) then
      raise exception 'Stale Academy course revision' using errcode='40001';
    end if;
    update public.eva_academy_courses set status=case when p_decision='PUBLISH' then 'PUBLISHED' else 'DRAFT' end,
      published_at=case when p_decision='PUBLISH' then now() else null end,
      published_by=case when p_decision='PUBLISH' then v_actor else null end,updated_at=now()
    where id=v_revision.entity_id and empresa_id=v_revision.empresa_id returning * into v_course;
    if not found then raise exception 'Course revision target missing' using errcode='22023'; end if;
  elsif v_revision.entity_type='MODULE' then
    if not exists(select 1 from public.eva_academy_modules module join public.eva_academy_courses course on course.id=module.course_id
      where module.id=v_revision.entity_id and module.content_version=v_revision.version and course.empresa_id=v_revision.empresa_id) then
      raise exception 'Stale Academy module revision' using errcode='40001';
    end if;
    if p_decision='PUBLISH' and not exists(select 1 from public.eva_academy_courses course
      join public.eva_academy_modules module on module.course_id=course.id
      where module.id=v_revision.entity_id and course.status='PUBLISHED') then
      raise exception 'Published course required before module publication' using errcode='42501';
    end if;
    update public.eva_academy_modules set status=case when p_decision='PUBLISH' then 'PUBLISHED' else 'DRAFT' end,
      updated_at=now() where id=v_revision.entity_id returning * into v_module;
    if not found then raise exception 'Module revision target missing' using errcode='22023'; end if;
  else
    if not exists(select 1 from public.eva_academy_lessons lesson join public.eva_academy_modules module on module.id=lesson.module_id
      join public.eva_academy_courses course on course.id=module.course_id
      where lesson.id=v_revision.entity_id and lesson.content_version=v_revision.version and course.empresa_id=v_revision.empresa_id) then
      raise exception 'Stale Academy lesson revision' using errcode='40001';
    end if;
    if p_decision='PUBLISH' and not exists(
      select 1 from public.eva_academy_modules module join public.eva_academy_courses course on course.id=module.course_id
      where module.id=(select lesson.module_id from public.eva_academy_lessons lesson where lesson.id=v_revision.entity_id)
        and module.status='PUBLISHED' and course.status='PUBLISHED'
    ) then raise exception 'Published course and module required before lesson publication' using errcode='42501'; end if;
    update public.eva_academy_lessons set status=case when p_decision='PUBLISH' then 'PUBLISHED' else 'DRAFT' end,
      published_at=case when p_decision='PUBLISH' then now() else null end,
      published_by=case when p_decision='PUBLISH' then v_actor else null end,updated_at=now()
    where id=v_revision.entity_id returning * into v_lesson;
    if not found then raise exception 'Lesson revision target missing' using errcode='22023'; end if;
  end if;
  update private.eva_academy_content_revisions set status=case when p_decision='PUBLISH' then 'PUBLISHED' else 'REJECTED' end,
    reviewed_by=v_actor,reviewed_at=now(),review_reason=left(trim(p_reason),500) where id=v_revision.id returning * into v_revision;
  v_response:=jsonb_build_object('revisionId',v_revision.id,'status',v_revision.status,'externalEffects',false);
  perform private.eva_academy_record_command(v_revision.empresa_id,
    'academy.content.review',
    'ACADEMY_'||v_revision.entity_type,v_revision.entity_id,p_idempotency_key,
    jsonb_build_object('revisionId',v_revision.id,'version',v_revision.version,'decision',p_decision,
      'maker',v_revision.created_by,'reviewer',v_actor,'reason',left(trim(p_reason),500),
      'requestHash',v_hash,'response',v_response),
    'CLEVEL_DECISION',v_actor);
  return v_response;
end;
$$;

revoke all on function public.eva_academy_course_propose(uuid,uuid,text,text,text,uuid,uuid,integer,text,text) from public,anon;
revoke all on function public.eva_academy_lesson_propose(uuid,uuid,text,text,text,jsonb,integer,boolean,text) from public,anon;
revoke all on function public.eva_academy_module_propose(uuid,uuid,text,text,text,integer,text) from public,anon;
revoke all on function public.eva_academy_issue_certification(uuid,text) from public,anon;
revoke all on function public.eva_academy_content_review(uuid,text,text,text) from public,anon;
grant execute on function public.eva_academy_course_propose(uuid,uuid,text,text,text,uuid,uuid,integer,text,text) to authenticated;
grant execute on function public.eva_academy_lesson_propose(uuid,uuid,text,text,text,jsonb,integer,boolean,text) to authenticated;
grant execute on function public.eva_academy_module_propose(uuid,uuid,text,text,text,integer,text) to authenticated;
grant execute on function public.eva_academy_issue_certification(uuid,text) to authenticated;
grant execute on function public.eva_academy_content_review(uuid,text,text,text) to authenticated;

-- Content tables cannot be queried directly by learner clients; use the safe snapshot.
drop policy if exists eva_academy_courses_read on public.eva_academy_courses;
drop policy if exists eva_academy_modules_read on public.eva_academy_modules;
drop policy if exists eva_academy_lessons_read on public.eva_academy_lessons;
create policy eva_academy_courses_read on public.eva_academy_courses for select to authenticated
  using(false);
create policy eva_academy_modules_read on public.eva_academy_modules for select to authenticated
  using(false);
create policy eva_academy_lessons_read on public.eva_academy_lessons for select to authenticated
  using(false);

-- Global read policies cannot expose other learners' progress. RPC snapshot is scoped above.
drop policy if exists eva_academy_enrollments_read on public.eva_academy_enrollments;
create policy eva_academy_enrollments_read on public.eva_academy_enrollments for select to authenticated
  using(user_id=auth.uid());
drop policy if exists eva_academy_lesson_progress_read on public.eva_academy_lesson_progress;
create policy eva_academy_lesson_progress_read on public.eva_academy_lesson_progress for select to authenticated
  using(exists(select 1 from public.eva_academy_enrollments e where e.id=enrollment_id and e.user_id=auth.uid()));
drop policy if exists eva_academy_certifications_read on public.eva_academy_certifications;
create policy eva_academy_certifications_read on public.eva_academy_certifications for select to authenticated
  using(user_id=auth.uid());

-- Dedicated proposal/publish authority; publishing capability is derived only for C-Level.
insert into public.eva_command_catalog(command_type,domain,record_type,mutation_mode,required_capability,risk_class,requires_human_approval,external_effect)
values
 ('academy.content.review','PEOPLE','ACADEMY_CONTENT_REVISION','CUSTOM','academy.content.publish','HIGH',true,false),
 ('academy.course.propose','PEOPLE','ACADEMY_COURSE','CUSTOM','academy.content.propose','HIGH',false,false),
 ('academy.module.propose','PEOPLE','ACADEMY_MODULE','CUSTOM','academy.content.propose','HIGH',false,false),
 ('academy.lesson.propose','PEOPLE','ACADEMY_LESSON','CUSTOM','academy.content.propose','HIGH',false,false),
 ('academy.certify','PEOPLE','ACADEMY_CERTIFICATION','CUSTOM','academy.learn','HIGH',false,false)
on conflict(command_type) do update set required_capability=excluded.required_capability,
  risk_class=excluded.risk_class,mutation_mode=excluded.mutation_mode,
  requires_human_approval=excluded.requires_human_approval,external_effect=false,active=true;

-- Legacy generic course upsert cannot bypass the versioned typed publisher.
update public.eva_command_catalog set active=false where command_type='academy.course.upsert';
update public.eva_command_catalog set required_capability='academy.learn',risk_class='MEDIUM',active=true
  where command_type in ('academy.enroll','academy.lesson.complete');

commit;
