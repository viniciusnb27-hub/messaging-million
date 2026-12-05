-- Academy certification hardening.
-- A learner may complete training, but a certificate that grants an EVA capability
-- is a privilege change and therefore requires an org manager distinct from the learner.

begin;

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
  if v_actor is null then
    raise exception 'Authentication required' using errcode='42501';
  end if;

  select * into v_enrollment
  from public.eva_academy_enrollments
  where id=p_enrollment_id
  for update;
  if not found then raise exception 'Enrollment not found' using errcode='22023'; end if;

  select * into v_course
  from public.eva_academy_courses
  where id=v_enrollment.course_id;
  if not found then raise exception 'Course not found' using errcode='22023'; end if;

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
    v_course.course_key||':v1','ACTIVE',coalesce(v_enrollment.best_score_bps,10000),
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
  returning * into v_cert;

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

commit;