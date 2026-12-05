-- LSX -> EVA: separa cortesia de quem paga na importação e dá ao dono um relatório só de contagens.
--
-- O que muda (aditivo; nada é apagado, nada vai para a LSX, nenhuma mensagem sai):
--   1. private.eva_clinic_lsx_import_class: classifica o cadastro da LSX em PAGANTE_LSX (ativo com
--      plano e vigência), CORTESIA_CANDIDATA (ativo sem plano vigente) ou INATIVO.
--   2. eva_clinic_lsx_import_apply_page passa a contar as classes em counters.classes, inclusive no
--      DRY_RUN (que continua sem gravar nada).
--   3. eva_clinic_lsx_import_one: só a CORTESIA_CANDIDATA fica ELIGIBLE para a cortesia da Diretoria;
--      pagante e inativo ficam NOT_REQUIRED. A cortesia segue dependendo da Diretoria conceder.
--   4. public.eva_clinic_lsx_import_report: relatório agregado (só contagens, sem CPF, telefone ou
--      nome) da última rodada e dos recibos, para o dono aprovar antes do APPLY. Só service_role.
-- A importação em produção continua desligada pelo flag eva.clinic_lsx_import (padrão false).
begin;

create function private.eva_clinic_lsx_import_class(p_status text,p_plan integer,p_expiry date)
returns text language sql stable security invoker set search_path='' as $$
 select case
  when p_status='INACTIVE' then 'INATIVO'
  when p_status='ACTIVE' and coalesce(p_plan,0)>0 and p_expiry is not null and p_expiry>=current_date then 'PAGANTE_LSX'
  when p_status='ACTIVE' then 'CORTESIA_CANDIDATA'
  else 'SEM_STATUS' end;
$$;
revoke all on function private.eva_clinic_lsx_import_class(text,integer,date) from public,anon,authenticated,service_role;

create function private.eva_clinic_lsx_import_class_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'clinic_lsx_class_definition_mismatch: %',p_target; end if;
 execute replace(d,p_old,p_new);
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'clinic_lsx_class_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_lsx_import_class_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_lsx_import_class_patch('private.eva_clinic_lsx_import_one(private.eva_clinic_lsx_import_runs,jsonb)',
 $old$courtesy_status='ELIGIBLE',courtesy_next_attempt_at=null$old$,
 $new$courtesy_status=case when private.eva_clinic_lsx_import_class(v_status,v_plan,v_expiry)='CORTESIA_CANDIDATA' then 'ELIGIBLE' else 'NOT_REQUIRED' end,courtesy_next_attempt_at=null$new$);

select private.eva_clinic_lsx_import_class_patch('public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer)',
 $old$page jsonb:='{}'::jsonb; c jsonb;$old$,
 $new$page jsonb:='{}'::jsonb; c jsonb; klass text;$new$);
select private.eva_clinic_lsx_import_class_patch('public.eva_clinic_lsx_import_apply_page(uuid,integer,jsonb,integer,integer)',
 $old$outcome:=result->>'outcome'; code:=result->>'code';$old$,
 $new$outcome:=result->>'outcome'; code:=result->>'code';
  if outcome in ('NEW','UPDATED','UNCHANGED','ALREADY_BOUND','CONFLICT') then
   klass:=private.eva_clinic_lsx_import_class(item->>'providerStatus',
    case when coalesce(item->>'planId','') ~ '^[0-9]{1,9}$' then (item->>'planId')::integer end,
    case when coalesce(item->>'planExpiry','') ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' then (item->>'planExpiry')::date end);
   c:=jsonb_set(c,'{classes}',coalesce(c->'classes','{}'::jsonb),true);
   c:=jsonb_set(c,array['classes',klass],to_jsonb(coalesce((c#>>array['classes',klass])::integer,0)+1));
  end if;$new$);

drop function private.eva_clinic_lsx_import_class_patch(regprocedure,text,text);

-- SECURITY DEFINER (justificativa): lê tabelas do schema private, sem GRANT a nenhum papel; devolve só
-- contagens. Exige service_role e só service_role tem EXECUTE.
create function public.eva_clinic_lsx_import_report(p_empresa_id uuid,p_product_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare r private.eva_clinic_lsx_import_runs; v_totals jsonb; v_class jsonb; v_courtesy jsonb; v_status jsonb;
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null then raise exception 'lsx_import_scope_invalid' using errcode='22023'; end if;
 select * into r from private.eva_clinic_lsx_import_runs where empresa_id=p_empresa_id and product_id=p_product_id
  order by started_at desc limit 1;
 select jsonb_build_object('total',count(*),'importados',count(*) filter(where status='IMPORTED'),
   'conflitos',count(*) filter(where status='CONFLICT')) into v_totals
  from private.eva_clinic_lsx_import_patients where empresa_id=p_empresa_id and product_id=p_product_id;
 select coalesce(jsonb_object_agg(k,n),'{}'::jsonb) into v_class from (
  select private.eva_clinic_lsx_import_class(provider_status,provider_plan_id,provider_plan_expiry) k,count(*) n
  from private.eva_clinic_lsx_import_patients where empresa_id=p_empresa_id and product_id=p_product_id and status='IMPORTED' group by 1) a;
 select coalesce(jsonb_object_agg(courtesy_status,n),'{}'::jsonb) into v_courtesy from (
  select courtesy_status,count(*) n from private.eva_clinic_lsx_import_patients
  where empresa_id=p_empresa_id and product_id=p_product_id and status='IMPORTED' group by 1) b;
 select coalesce(jsonb_object_agg(s,n),'{}'::jsonb) into v_status from (
  select coalesce(cs.status,'SEM_HISTORICO') s,count(*) n
  from private.eva_clinic_lsx_import_patients p
  left join lateral public.eva_client_status(p_empresa_id,array[p.client_id]) cs on true
  where p.empresa_id=p_empresa_id and p.product_id=p_product_id and p.status='IMPORTED' group by 1) c;
 return jsonb_build_object(
  'ultimaRodada',case when r.id is null then null else jsonb_build_object('modo',r.mode,'situacao',r.status,'paginasLidas',r.pages_read,
    'totalNaLsx',r.provider_count,'sumiramDaLsx',r.missing_count,'contagens',r.counters,'terminouEm',r.finished_at) end,
  'recibos',v_totals,'importadosPorClasse',v_class,'cortesiaDosImportados',v_courtesy,'statusNaEva',v_status,
  'regra','PAGANTE_LSX = ativo na LSX com plano vigente; CORTESIA_CANDIDATA = ativo sem plano vigente; INATIVO = inativo na LSX. Só a candidata fica elegível a cortesia, e a Diretoria é quem concede.',
  'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_report(uuid,uuid) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_report(uuid,uuid) to service_role;

commit;
