insert into public.crm_empresas values ('00000000-0000-4000-8000-000000000001');
insert into auth.users values ('00000000-0000-4000-8000-000000000002');
insert into public.eva_academy_courses(id,empresa_id,course_key,title,status,pass_score_bps)
 values('00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000001','fixture','Synthetic only','PUBLISHED',7000);
insert into public.eva_academy_modules(id,course_id,module_key,title,status)
 values('00000000-0000-4000-8000-000000000004','00000000-0000-4000-8000-000000000003','fixture','Synthetic only','PUBLISHED');
insert into public.eva_academy_lessons(id,module_id,lesson_key,title,lesson_type,content,status)
 values('00000000-0000-4000-8000-000000000005','00000000-0000-4000-8000-000000000004','fixture','Synthetic only','CONTENT','{"text":"Synthetic lesson","answer_key":"never expose"}','PUBLISHED');
insert into public.eva_academy_enrollments(id,empresa_id,course_id,user_id)
 values('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000001','00000000-0000-4000-8000-000000000003','00000000-0000-4000-8000-000000000002');
select set_config('fixture.actor','00000000-0000-4000-8000-000000000002',false);
select set_config('fixture.member','yes',false);
do $$
declare s jsonb; r jsonb;
begin
 s:=public.eva_academy_snapshot('00000000-0000-4000-8000-000000000001');
 if s#>>'{lessons,0,content_text}' is distinct from 'Synthetic lesson' or s::text like '%answer_key%' then raise exception 'unsafe or missing projection'; end if;
 r:=public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-complete-initial');
 if r#>'{progress,score_bps}' is distinct from 'null'::jsonb or r#>>'{enrollment,status}'='PASSED' then raise exception 'content invented score or pass'; end if;
 begin
  perform public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',10000,'{}','fixture-reject-score');
  raise exception 'score unexpectedly accepted';
 exception when insufficient_privilege then null;
 end;
 perform set_config('fixture.member','no',false);
 begin
  perform public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-membership-denied');
  raise exception 'removed membership unexpectedly accepted';
 exception when insufficient_privilege then null;
 end;
 perform set_config('fixture.member','yes',false);
 update public.eva_academy_lessons set lesson_type='QUIZ' where id='00000000-0000-4000-8000-000000000005';
 begin
  perform public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-quiz-denied');
  raise exception 'missing assessment unexpectedly accepted';
 exception when insufficient_privilege then null;
 end;
 update public.eva_academy_lessons set lesson_type='CONTENT',content='{}' where id='00000000-0000-4000-8000-000000000005';
 begin
  perform public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-content-denied');
  raise exception 'missing content unexpectedly accepted';
 exception when invalid_parameter_value then null;
 end;
 update public.eva_academy_lessons set content='{"text":"Synthetic lesson"}',status='DRAFT' where id='00000000-0000-4000-8000-000000000005';
 s:=public.eva_academy_snapshot('00000000-0000-4000-8000-000000000001');
 if jsonb_array_length(s->'lessons')<>0 then raise exception 'draft exposed'; end if;
 begin
  perform public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-draft-denied');
  raise exception 'draft completion accepted';
 exception when invalid_parameter_value then null;
 end;
 update public.eva_academy_lessons set status='PUBLISHED' where id='00000000-0000-4000-8000-000000000005';
 update public.eva_academy_lesson_progress set score_bps=8000 where lesson_id='00000000-0000-4000-8000-000000000005';
 r:=public.eva_academy_complete_lesson('00000000-0000-4000-8000-000000000006','00000000-0000-4000-8000-000000000005',null,'{}','fixture-score-history');
 if (r#>>'{progress,score_bps}')::integer<>8000 then raise exception 'historical score changed'; end if;
end $$;
