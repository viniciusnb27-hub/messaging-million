-- Degustação: prova de posse antes da consulta grátis (revisão de 25/10, item 19).
--
-- Antes: a degustação concedida virava ATIVA quando o portal do paciente era ativado, com o CPF
-- digitado no portal e sem prova de que a pessoa é dona dele. Bastava um lead com telefone novo
-- e um CPF qualquer para ganhar consulta grátis em nome de outra pessoa.
--
-- Agora private.eva_clinic_degustacao_activate exige, antes de ligar o acesso:
-- * Telefone: o usuário do portal tem telefone confirmado (auth.users.phone_confirmed_at, o OTP
--   do primeiro acesso). Uma degustação por telefone confirmado no produto, para sempre: o
--   telefone do portal não pode ser o telefone (ou o telefone do portal) de outra degustação.
--   Telefone já usado cancela esta degustação (como o CPF já usado).
-- * Nome × CPF: o nome do portal precisa conferir (primeiro e último nome, sem acento) com
--   qualquer outro cadastro da empresa que já tenha o mesmo CPF (cliente financeiro ou outra
--   identidade). Sem nome no portal também não ativa.
-- Sem telefone confirmado, nome divergente ou sem nome: a degustação fica CONCEDIDA (sem
-- acesso), abre item para a Diretoria (clinic_degustacao_identity_review) e o agendador tenta de
-- novo. Nenhum dado pessoal sai do banco: o item leva só ids e o código do motivo.
-- Sem provedor, segredo ou cobrança.
begin;

alter table private.eva_clinic_degustacoes add column portal_phone_sha256 text
  check (portal_phone_sha256 is null or portal_phone_sha256 ~ '^[0-9a-f]{64}$');
create unique index eva_clinic_degustacoes_portal_phone_uq on private.eva_clinic_degustacoes(empresa_id,product_id,portal_phone_sha256)
  where portal_phone_sha256 is not null;

-- Mesmo nome? Primeiro e último nome, minúsculos e sem acento. Sem EXECUTE para a API.
create function private.eva_clinic_degustacao_same_name(p_a text,p_b text)
returns boolean language sql immutable set search_path='' as $$
  with n as (
    select regexp_split_to_array(btrim(regexp_replace(translate(lower(coalesce(x,'')),
      'áàâãäéèêëíìîïóòôõöúùûüçñ','aaaaaeeeeiiiiooooouuuucn'),'[^a-z]+',' ','g')),' ') t, i
    from (values (p_a,1),(p_b,2)) v(x,i))
  select coalesce((select a.t[1]<>'' and a.t[1]=b.t[1]
      and (cardinality(a.t)=1 or cardinality(b.t)=1 or a.t[cardinality(a.t)]=b.t[cardinality(b.t)])
    from n a, n b where a.i=1 and b.i=2),false);
$$;
revoke all on function private.eva_clinic_degustacao_same_name(text,text) from public,anon,authenticated,service_role;

-- Prova de posse da degustação. Devolve o resultado (OK, WAITING_PORTAL, PHONE_NOT_CONFIRMED,
-- PHONE_ALREADY_USED, NAME_MISSING, CPF_NAME_MISMATCH) e o hash do telefone confirmado.
-- Sem EXECUTE para a API: só private.eva_clinic_degustacao_activate (DEFINER) chama.
create function private.eva_clinic_degustacao_identity_proof(d private.eva_clinic_degustacoes)
returns jsonb language plpgsql set search_path='' as $$
declare v_user uuid; v_name text; v_cpf text; v_phone text; v_hash text; v_code text;
begin
  select al.user_id,ip.display_name,ip.cpf_digits into v_user,v_name,v_cpf
    from public.eva_client_auth_links al
    join public.eva_identity_profiles ip on ip.user_id=al.user_id and ip.status='active'
    where al.empresa_id=d.empresa_id and al.client_id=d.client_id and al.status='ACTIVE'
      and private.eva_clinic_valid_cpf(ip.cpf_digits)
    order by al.created_at desc limit 1;
  if v_user is null then return jsonb_build_object('outcome','WAITING_PORTAL'); end if;
  select private.eva_clinic_degustacao_phone_digits(u.phone) into v_phone
    from auth.users u where u.id=v_user and u.phone_confirmed_at is not null;
  if v_phone is null then
    v_code:='PHONE_NOT_CONFIRMED';
  else
    v_hash:=private.eva_clinic_degustacao_sha(v_phone);
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-degustacao-phone:'||v_hash,0));
    if exists(select 1 from private.eva_clinic_degustacoes o where o.empresa_id=d.empresa_id and o.product_id=d.product_id
        and o.id<>d.id and (o.phone_sha256=v_hash or o.portal_phone_sha256=v_hash)) then
      v_code:='PHONE_ALREADY_USED';
    end if;
  end if;
  if v_code is null and length(btrim(coalesce(v_name,'')))<3 then v_code:='NAME_MISSING'; end if;
  if v_code is null and exists(select 1 from (
      select f.legal_name nm from public.eva_finance_customers f
        where f.empresa_id=d.empresa_id and f.person_kind='person'
          and regexp_replace(coalesce(f.document,''),'[^0-9]','','g')=v_cpf
      union all
      select ip2.display_name from public.eva_identity_profiles ip2 where ip2.cpf_digits=v_cpf and ip2.user_id<>v_user
    ) other where length(btrim(coalesce(other.nm,'')))>=3 and not private.eva_clinic_degustacao_same_name(other.nm,v_name)) then
    v_code:='CPF_NAME_MISMATCH';
  end if;
  if v_code in ('PHONE_NOT_CONFIRMED','NAME_MISSING','CPF_NAME_MISMATCH') then
    insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
    values(d.empresa_id,d.product_id,'clinic.degustacao',d.id,'clinic_degustacao_identity_review','WARNING',
      jsonb_build_object('clientId',d.client_id,'degustacaoId',d.id,'reasonCode',v_code,
        'action',case v_code
          when 'PHONE_NOT_CONFIRMED' then 'Degustação aguardando: o paciente ainda não confirmou o telefone no portal.'
          when 'NAME_MISSING' then 'Degustação aguardando: o portal do paciente está sem nome.'
          else 'Degustação aguardando: o nome do portal não confere com outro cadastro do mesmo CPF. Conferir antes de liberar.' end,
        'externalEffects',false))
    on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
  end if;
  return jsonb_build_object('outcome',coalesce(v_code,'OK'),'portalPhoneSha256',v_hash);
end; $$;
revoke all on function private.eva_clinic_degustacao_identity_proof(private.eva_clinic_degustacoes) from public,anon,authenticated,service_role;

-- A ativação passa pela prova (trechos exatos de 20261026210000; dono, ACL, DEFINER e
-- search_path iguais).
create function private.eva_clinic_degustacao_prova_patch(p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
  t regprocedure:='private.eva_clinic_degustacao_activate(uuid,text)'::regprocedure;
begin
  select * into strict b from pg_catalog.pg_proc where oid=t;
  d:=pg_catalog.pg_get_functiondef(t);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_degustacao_prova_patch_mismatch'; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=t;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_degustacao_prova_security_changed'; end if;
end; $$;
revoke all on function private.eva_clinic_degustacao_prova_patch(text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_degustacao_prova_patch(
 $old$  v_cfg_days integer; v_ends timestamptz; v_command uuid;$old$,
 $new$  v_cfg_days integer; v_ends timestamptz; v_command uuid; v_proof jsonb; v_portal_phone text;$new$);

select private.eva_clinic_degustacao_prova_patch(
 $old$  if v_cpf is null then return jsonb_build_object('outcome','WAITING_PORTAL'); end if;$old$,
 $new$  if v_cpf is null then return jsonb_build_object('outcome','WAITING_PORTAL'); end if;
  -- 20261026490400: confirmed phone (one free trial per phone) and name x CPF before any access.
  v_proof:=private.eva_clinic_degustacao_identity_proof(d);
  if v_proof->>'outcome'='WAITING_PORTAL' then return jsonb_build_object('outcome','WAITING_PORTAL'); end if;
  if v_proof->>'outcome'='PHONE_ALREADY_USED' then
    v_after:=private.eva_clinic_degustacao_finish(d,'CANCELADA','phone_already_used',p_actor);
    return jsonb_build_object('outcome','PHONE_ALREADY_USED','degustacaoId',d.id);
  end if;
  if v_proof->>'outcome'<>'OK' then
    return jsonb_build_object('outcome','IDENTITY_REVIEW','reason',v_proof->>'outcome','degustacaoId',d.id);
  end if;
  v_portal_phone:=v_proof->>'portalPhoneSha256';$new$);

select private.eva_clinic_degustacao_prova_patch(
 $old$  update private.eva_clinic_degustacoes set status='ATIVA',cpf_sha256=v_hash,portal_activated_at=now(),ends_at=v_ends$old$,
 $new$  update private.eva_clinic_degustacoes set status='ATIVA',cpf_sha256=v_hash,portal_activated_at=now(),ends_at=v_ends,
    portal_phone_sha256=v_portal_phone$new$);

drop function private.eva_clinic_degustacao_prova_patch(text,text);

-- Telefone do portal: gravado uma vez, na ativação.
create function private.eva_clinic_degustacao_portal_phone_guard()
returns trigger language plpgsql set search_path='' as $$
begin
  if old.portal_phone_sha256 is not null and new.portal_phone_sha256 is distinct from old.portal_phone_sha256 then
    raise exception 'clinic_degustacao_record_immutable' using errcode='42501';
  end if;
  return new;
end; $$;
revoke all on function private.eva_clinic_degustacao_portal_phone_guard() from public,anon,authenticated,service_role;
create trigger eva_clinic_degustacao_portal_phone_guard before update on private.eva_clinic_degustacoes
  for each row execute function private.eva_clinic_degustacao_portal_phone_guard();

notify pgrst,'reload schema';
commit;
