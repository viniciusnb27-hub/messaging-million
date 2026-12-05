-- Dependente exige CPF válido e celular (decisão do dono, 28/10/2026).
--
-- Para cadastrar um dependente (ou uma vida de plano empresa) é obrigatório
-- CPF válido e telefone celular. O celular pode ser o mesmo do titular (menor
-- sem celular): o banco não exige que seja diferente.
--
-- A regra vale nas RPCs de cadastro, em todos os caminhos:
-- * portal, compra do plano com dependentes: eva_patient_plan_prepare
--   (campo novo dependent_phones, um celular por CPF, na mesma ordem);
-- * portal, vaga de dependente depois de pago: eva_patient_plan_dependent_slot_assign
--   (parâmetro novo p_phone);
-- * portal, vidas do plano empresa pós-pago: eva_patient_postpaid_life_add
--   (parâmetro novo p_phone);
-- * Eva/CRM (Diretoria, ficha do cliente): eva_clinic_relationship_upsert
--   (parâmetros novos p_dependent_cpf e p_dependent_phone; vale para relação
--   DEPENDENT ativa).
-- Para a sessão do WhatsApp (cadastro pelo chat) a validação pronta é
-- public.eva_dependente_validar_cadastro(p_cpf, p_telefone), só service_role.
--
-- Mensagens: o código vai no MESSAGE da exceção (a tela troca por texto) e o
-- texto em português vai em DETAIL e HINT.
--   patient_dependent_cpf_invalid    CPF ausente ou inválido
--   patient_dependent_phone_required celular ausente
--   patient_dependent_phone_invalid  celular sem DDD ou que não é celular
--
-- Dependentes antigos NÃO são invalidados: as colunas novas aceitam nulo e
-- nada é apagado ou alterado nos cadastros existentes. A contagem dos que
-- ficam sem celular vai no relatório para o dono decidir.
--
-- Fora desta migration (decisão pendente, ver relatório): a ponte do Super
-- Gestor (sg_apply_telemedicine_lives) ativa dependente sem CPF por contrato
-- com o parceiro; mexer ali derrubaria a integração até o worker enviar celular.
--
-- Os corpos de função com assinatura nova são recriados por inteiro (a
-- assinatura antiga é apagada para não sobrar caminho sem celular). O
-- eva_patient_plan_prepare mantém a assinatura e recebe trechos exatos (mesma
-- técnica de 20261011032236 / 20261023110300): se a definição publicada for
-- outra, a migration falha em vez de sobrescrever.
begin;

-- ---------------------------------------------------------------------------
-- 1. Colunas novas (nulo para os dependentes antigos).
-- ---------------------------------------------------------------------------
alter table private.eva_patient_plan_slots add column if not exists phone_e164 text;
alter table private.eva_finance_postpaid_lives add column if not exists phone_e164 text;
alter table private.eva_patient_plan_slots
  add constraint eva_patient_plan_slots_phone_e164_chk check (phone_e164 is null or phone_e164 ~ '^55[1-9]{2}9[0-9]{8}$');
alter table private.eva_finance_postpaid_lives
  add constraint eva_finance_postpaid_lives_phone_e164_chk check (phone_e164 is null or phone_e164 ~ '^55[1-9]{2}9[0-9]{8}$');

-- ---------------------------------------------------------------------------
-- 2. Validação única (privada, sem acesso a dados).
-- ---------------------------------------------------------------------------
-- Mesma regra do portal (patientWhatsAppPhone): aceita com ou sem +55 e com ou
-- sem o 9; o 9 só entra em número de 8 dígitos na faixa de celular (6 a 9).
-- Fixo (2 a 5) nunca ganha o 9. Devolve 55 + DDD + 9 dígitos, ou nulo.
create function private.eva_dependente_celular(p_phone text)
returns text language sql immutable security invoker set search_path = '' as $$
  with d as (
    select regexp_replace(regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g'), '^0+', '') as x
  ), n as (
    select case when x ~ '^55' and length(x) > 11 then substr(x, 3) else x end as x from d
  )
  select case
    when x ~ '^[1-9]{2}9[0-9]{8}$' then '55' || x
    when x ~ '^[1-9]{2}[6-9][0-9]{7}$' then '55' || substr(x, 1, 2) || '9' || substr(x, 3)
    else null
  end from n;
$$;
revoke all on function private.eva_dependente_celular(text) from public, anon, authenticated, service_role;

create function private.eva_dependente_contato_check(p_cpf text, p_phone text)
returns jsonb language plpgsql stable security invoker set search_path = '' as $$
declare cpf text := regexp_replace(coalesce(p_cpf, ''), '[^0-9]', '', 'g'); tel text;
begin
  if not coalesce(private.eva_clinic_valid_cpf(cpf), false) then
    return jsonb_build_object('ok', false, 'codigo', 'patient_dependent_cpf_invalid',
      'mensagem', 'Informe um CPF válido para o dependente (11 números).');
  end if;
  if nullif(btrim(coalesce(p_phone, '')), '') is null then
    return jsonb_build_object('ok', false, 'codigo', 'patient_dependent_phone_required',
      'mensagem', 'Informe o celular do dependente, com DDD. Se for menor sem celular, use o celular do titular.');
  end if;
  tel := private.eva_dependente_celular(p_phone);
  if tel is null then
    return jsonb_build_object('ok', false, 'codigo', 'patient_dependent_phone_invalid',
      'mensagem', 'Confira o celular do dependente: precisa ter DDD e ser um celular (começa com 9).');
  end if;
  return jsonb_build_object('ok', true, 'cpf', cpf, 'telefone', tel);
end; $$;
revoke all on function private.eva_dependente_contato_check(text, text) from public, anon, authenticated, service_role;

-- Só o celular (a compra do plano valida o CPF por conta própria, antes).
create function private.eva_dependente_exigir_celular(p_phone text)
returns text language plpgsql stable security invoker set search_path = '' as $$
declare tel text;
begin
  if nullif(btrim(coalesce(p_phone, '')), '') is null then
    raise exception using message = 'patient_dependent_phone_required', errcode = '22023',
      detail = 'Informe o celular do dependente, com DDD. Se for menor sem celular, use o celular do titular.',
      hint = 'Informe o celular do dependente, com DDD. Se for menor sem celular, use o celular do titular.';
  end if;
  tel := private.eva_dependente_celular(p_phone);
  if tel is null then
    raise exception using message = 'patient_dependent_phone_invalid', errcode = '22023',
      detail = 'Confira o celular do dependente: precisa ter DDD e ser um celular (começa com 9).',
      hint = 'Confira o celular do dependente: precisa ter DDD e ser um celular (começa com 9).';
  end if;
  return tel;
end; $$;
revoke all on function private.eva_dependente_exigir_celular(text) from public, anon, authenticated, service_role;

-- CPF e celular juntos; devolve o celular normalizado (55 + DDD + 9 dígitos).
create function private.eva_dependente_exigir_contato(p_cpf text, p_phone text)
returns text language plpgsql stable security invoker set search_path = '' as $$
declare r jsonb := private.eva_dependente_contato_check(p_cpf, p_phone);
begin
  if not (r ->> 'ok')::boolean then
    raise exception using message = r ->> 'codigo', errcode = '22023', detail = r ->> 'mensagem', hint = r ->> 'mensagem';
  end if;
  return r ->> 'telefone';
end; $$;
revoke all on function private.eva_dependente_exigir_contato(text, text) from public, anon, authenticated, service_role;

-- Cadastro de dependente pelo chat (sessão do WhatsApp): valida e devolve o
-- que gravar. Nunca levanta erro: {ok, cpf, telefone} ou {ok:false, codigo, mensagem}.
-- SECURITY DEFINER só para alcançar os ajudantes privados; não lê nem grava
-- dado nenhum, search_path vazio, e só o service_role executa.
-- SECURITY DEFINER (justificativa): só alcança os ajudantes do schema private; não lê nem grava dado nenhum, search_path vazio, sem EXECUTE para anon e authenticated.
create function public.eva_dependente_validar_cadastro(p_cpf text, p_telefone text)
returns jsonb language sql stable security definer set search_path = '' as $$
  select private.eva_dependente_contato_check(p_cpf, p_telefone);
$$;
revoke all on function public.eva_dependente_validar_cadastro(text, text) from public, anon, authenticated;
grant execute on function public.eva_dependente_validar_cadastro(text, text) to service_role;

-- ---------------------------------------------------------------------------
-- 3. Portal: vaga de dependente depois de pago (assinatura nova com celular).
-- ---------------------------------------------------------------------------
drop function public.eva_patient_plan_dependent_slot_assign(uuid, integer, text, text);
-- SECURITY DEFINER (justificativa): mesma função de antes, só ganhou o celular; o paciente não tem acesso às tabelas private e o corpo confere o ator (prova nativa) e o contrato do titular.
create function public.eva_patient_plan_dependent_slot_assign(p_contract_id uuid, p_slot_no integer, p_cpf text, p_idempotency_key text, p_phone text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare scope jsonb; c public.eva_finance_contracts; slot private.eva_patient_plan_slots; prior public.eva_commands;
 fingerprint text; payload jsonb; result jsonb; command_id uuid:=gen_random_uuid(); uid uuid:=auth.uid(); tel text;
begin
 if not private.eva_patient_plan_native_actor(uid,jsonb_build_object('nativeSessionId',auth.jwt()->>'session_id',
  'nativeProof',coalesce(nullif(current_setting('request.headers',true),'')::jsonb->>'x-eva-patient-proof',''))) then
  raise exception 'patient_plan_slot_access_denied' using errcode='42501'; end if;
 scope:=private.eva_patient_plan_scope(uid,false);
 if p_cpf is null or p_cpf !~ '^[0-9]{11}$' or not private.eva_clinic_valid_cpf(p_cpf)
  or p_slot_no is null or p_slot_no<1 or coalesce(p_idempotency_key,'') !~ '^[A-Za-z0-9_-]{16,100}$' then
  raise exception 'patient_plan_slot_invalid' using errcode='22023'; end if;
 tel:=private.eva_dependente_exigir_contato(p_cpf,p_phone);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||p_cpf,0));
 select * into c from public.eva_finance_contracts where id=p_contract_id and empresa_id=(scope->>'empresaId')::uuid for update;
 if c.id is null or c.source_lead_id is distinct from (scope->>'clientId')::uuid or not(c.commercial_snapshot ? 'patientPlan')
  or (c.commercial_snapshot#>>'{offer,sale_product_id}')::uuid is distinct from (scope->>'productId')::uuid
  or c.status not in ('draft','active') or c.cancelled_at is not null
  or not exists(select 1 from public.eva_commands cmd where cmd.id=(c.commercial_snapshot->>'preparationCommandId')::uuid
   and cmd.command_type='patient.plan.prepare' and cmd.status='EXECUTED' and cmd.actor_user_id=uid and cmd.aggregate_id=c.id and cmd.empresa_id=c.empresa_id) then
  raise exception 'patient_plan_slot_access_denied' using errcode='42501'; end if;
 if c.status<>'active' or not private.eva_patient_plan_contract_received(c.id) then
  raise exception 'patient_plan_slot_payment_required' using errcode='42501'; end if;
 if p_slot_no>=(private.eva_patient_plan_effective(c.id)->>'totalLives')::integer
  or p_cpf=private.eva_patient_identity_cpf(uid) then
  raise exception 'patient_plan_slot_capacity_or_identity_invalid' using errcode='22023'; end if;
 fingerprint:=encode(extensions.digest(p_cpf,'sha256'),'hex');
 payload:=jsonb_build_object('contractId',c.id,'slotNo',p_slot_no,'cpfSha256',fingerprint);
 select * into prior from public.eva_commands where empresa_id=c.empresa_id and command_type='patient.plan.dependent.slot.assign' and idempotency_key=p_idempotency_key;
 if prior.id is not null then
  if prior.payload is distinct from payload or prior.actor_user_id is distinct from uid then raise exception 'patient_plan_slot_idempotency_conflict' using errcode='23505'; end if;
  return prior.result||jsonb_build_object('replayed',true);
 end if;
 select * into slot from private.eva_patient_plan_slots where contract_id=c.id and slot_no=p_slot_no for update;
 if slot.claimed_user_id is not null or slot.beneficiary_client_id is not null then raise exception 'patient_plan_slot_already_claimed' using errcode='42501'; end if;
 if exists(select 1 from private.eva_patient_plan_slots other join public.eva_finance_contracts other_contract on other_contract.id=other.contract_id
  where other.empresa_id=c.empresa_id and other.product_id=(scope->>'productId')::uuid and other.cpf_sha256=fingerprint
   and (other.contract_id<>c.id or other.slot_no<>p_slot_no) and other_contract.cancelled_at is null and other_contract.status in ('active','suspended') and private.eva_patient_plan_contract_received(other_contract.id)) then
  raise exception 'patient_plan_slot_identity_conflict' using errcode='23505'; end if;
 insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256,phone_e164)
 values(c.id,c.empresa_id,(scope->>'productId')::uuid,c.source_lead_id,p_slot_no,fingerprint,tel)
 on conflict(contract_id,slot_no) do update set cpf_sha256=excluded.cpf_sha256,phone_e164=excluded.phone_e164;
 result:=jsonb_build_object('assigned',true,'slotNo',p_slot_no,'claimed',false,'externalEffects',false);
 insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,result,actor_user_id)
 values(command_id,c.empresa_id,(scope->>'productId')::uuid,'patient.plan.dependent.slot.assign','finance.contract',c.id,p_idempotency_key,payload,
  'EXECUTED','patient.plan.self','HIGH',false,'FINANCE_CONTROL',result,uid);
 insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
 values(c.empresa_id,(scope->>'productId')::uuid,'finance.contract',c.id,'patient.plan.dependent.slot.assigned','FINANCE_CONTROL',
  jsonb_build_object('contractId',c.id,'slotNo',p_slot_no),command_id,uid);
 return result;
end; $function$;
revoke all on function public.eva_patient_plan_dependent_slot_assign(uuid, integer, text, text, text) from public, anon;
grant execute on function public.eva_patient_plan_dependent_slot_assign(uuid, integer, text, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. Portal: vidas do plano empresa pós-pago (assinatura nova com celular).
-- ---------------------------------------------------------------------------
drop function public.eva_patient_postpaid_life_add(uuid, text);
-- SECURITY DEFINER (justificativa): mesma função de antes, só ganhou o celular; grava em tabela private e confere o titular do contrato dentro (private.eva_patient_contract_holder).
create function public.eva_patient_postpaid_life_add(p_contract_id uuid, p_cpf text, p_phone text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare uid uuid:=auth.uid(); c public.eva_finance_contracts:=private.eva_patient_contract_holder(p_contract_id);
  digits text:=regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g'); h text; l private.eva_finance_postpaid_lives; used integer; tel text;
begin
  if not coalesce(private.eva_clinic_valid_cpf(digits),false) then
    raise exception 'patient_postpaid_life_cpf_invalid' using errcode='22023';
  end if;
  tel:=private.eva_dependente_exigir_celular(p_phone);
  select * into c from public.eva_finance_contracts where id=c.id for update;
  if not private.eva_finance_postpaid_lives_open(c.id) then
    raise exception 'patient_postpaid_lives_closed' using errcode='42501';
  end if;
  h:=encode(extensions.digest(digits,'sha256'),'hex');
  select * into l from private.eva_finance_postpaid_lives where contract_id=c.id and cpf_sha256=h and removed_at is null;
  if l.id is null then
    select count(*) into used from private.eva_finance_postpaid_lives where contract_id=c.id and removed_at is null;
    if used>=c.lives_count then raise exception 'patient_postpaid_lives_full' using errcode='42501'; end if;
    insert into private.eva_finance_postpaid_lives(empresa_id,product_id,contract_id,cpf_sha256,cpf_hint,added_by_user_id,phone_e164)
    values(c.empresa_id,coalesce(c.commercial_snapshot#>>'{offer,sale_product_id}',
      (select o.sale_product_id::text from public.eva_finance_offers o where o.id=c.offer_id))::uuid,c.id,h,right(digits,2),uid,tel);
  else
    -- Listar o mesmo CPF de novo é a edição: o celular novo vale.
    update private.eva_finance_postpaid_lives set phone_e164=tel where id=l.id;
  end if;
  if digits=private.eva_patient_identity_cpf(uid) and not private.eva_patient_principal_classified(uid) then
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('patient-plan-dependent:'||digits,0));
    perform private.eva_finance_postpaid_life_claim(uid,digits);
  end if;
  return private.eva_finance_postpaid_lives_view(c.id);
end; $function$;
revoke all on function public.eva_patient_postpaid_life_add(uuid, text, text) from public, anon;
grant execute on function public.eva_patient_postpaid_life_add(uuid, text, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Portal: compra do plano com dependentes (mesma assinatura, trechos exatos).
-- ---------------------------------------------------------------------------
create function private.eva_dependente_prepare_patch(p_target regprocedure, p_old text, p_new text, p_expected integer default 1)
returns void language plpgsql set search_path = '' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid = p_target;
  d := pg_catalog.pg_get_functiondef(p_target);
  if length(p_old) = 0 or (length(d) - length(replace(d, p_old, ''))) / length(p_old) <> p_expected then
    raise exception 'dependente_prepare_definition_mismatch: %', p_target; end if;
  execute replace(d, p_old, p_new);
  select * into strict a from pg_catalog.pg_proc where oid = p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
     or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
     or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'dependente_prepare_security_changed: %', p_target; end if;
end; $$;
revoke all on function private.eva_dependente_prepare_patch(regprocedure, text, text, integer) from public, anon, authenticated, service_role;

-- Chave nova aceita no corpo: dependent_phones (um celular por CPF, mesma ordem).
select private.eva_dependente_prepare_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$p_input-array['plan_code','dependent_cpfs','idempotency_key','company']<>'{}'::jsonb$old$,
 $new$p_input-array['plan_code','dependent_cpfs','idempotency_key','company','dependent_phones']<>'{}'::jsonb$new$);
select private.eva_dependente_prepare_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$fingerprints text[]:='{}'; count_cpfs integer:=0;$old$,
 $new$fingerprints text[]:='{}'; count_cpfs integer:=0; phones text[]:='{}';$new$);
-- Depois de validar e deduplicar os CPFs: com dependentes, um celular válido por CPF.
select private.eva_dependente_prepare_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$if (select count(distinct v) from unnest(fingerprints) v)<>count_cpfs then raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;$old$,
 $new$if (select count(distinct v) from unnest(fingerprints) v)<>count_cpfs then raise exception 'patient_plan_invalid_selection' using errcode='22023'; end if;
 if count_cpfs>0 then
  if not coalesce(case when jsonb_typeof(p_input->'dependent_phones')='array' then
    jsonb_array_length(p_input->'dependent_phones')=count_cpfs
    and not exists(select 1 from jsonb_array_elements(p_input->'dependent_phones') x where jsonb_typeof(x) is distinct from 'string') end,false) then
   raise exception using message='patient_dependent_phone_required', errcode='22023',
    detail='Informe o celular de cada dependente, com DDD. Se for menor sem celular, use o celular do titular.',
    hint='Informe o celular de cada dependente, com DDD. Se for menor sem celular, use o celular do titular.'; end if;
  for cpf in select jsonb_array_elements_text(p_input->'dependent_phones') loop
   phones:=array_append(phones,private.eva_dependente_exigir_celular(cpf));
  end loop;
 end if;$new$);
select private.eva_dependente_prepare_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256)$old$,
 $new$insert into private.eva_patient_plan_slots(contract_id,empresa_id,product_id,holder_client_id,slot_no,cpf_sha256,phone_e164)$new$);
select private.eva_dependente_prepare_patch('public.eva_patient_plan_prepare(jsonb)',
 $old$values(contract_id,t.empresa_id,t.product_id,(scope->>'clientId')::uuid,count_cpfs,fingerprints[count_cpfs]);$old$,
 $new$values(contract_id,t.empresa_id,t.product_id,(scope->>'clientId')::uuid,count_cpfs,fingerprints[count_cpfs],phones[count_cpfs]);$new$);
drop function private.eva_dependente_prepare_patch(regprocedure, text, text, integer);

-- ---------------------------------------------------------------------------
-- 6. Eva/CRM (Diretoria, ficha do cliente): relação DEPENDENT ativa exige CPF e celular.
-- ---------------------------------------------------------------------------
-- Os parâmetros novos vêm no fim, com padrão nulo. O CPF não é gravado em claro:
-- vão para a relação o hash, os 2 últimos dígitos e o celular normalizado.
-- Editar uma relação que já tem CPF e celular gravados (mudar só a validade,
-- por exemplo) não exige mandar de novo. Encerrar ou suspender não exige nada.
drop function public.eva_clinic_relationship_upsert(uuid, uuid, uuid, uuid, text, text, timestamp with time zone, jsonb, uuid);
-- SECURITY DEFINER (justificativa): mesma função de antes, só ganhou CPF e celular do dependente; confere a capacidade org.manage da empresa dentro e o CPF vai só como hash.
create function public.eva_clinic_relationship_upsert(
  p_empresa_id uuid, p_product_id uuid, p_responsible_client_id uuid, p_beneficiary_client_id uuid,
  p_relationship_type text, p_status text default 'ACTIVE'::text, p_valid_until timestamp with time zone default null::timestamp with time zone,
  p_metadata jsonb default '{}'::jsonb, p_id uuid default null::uuid,
  p_dependent_cpf text default null::text, p_dependent_phone text default null::text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'pg_catalog', 'public', 'private'
as $function$
declare v_id uuid:=coalesce(p_id,gen_random_uuid()); v_cmd jsonb; v_row public.eva_client_relationships;
  v_meta jsonb:=coalesce(p_metadata,'{}'::jsonb); v_old jsonb; v_contact jsonb;
begin
  if not private.eva_has_capability(p_empresa_id,'org.manage',auth.uid()) then
    raise exception 'Clinic relationship management denied' using errcode='42501';
  end if;
  if p_relationship_type='DEPENDENT' and p_status='ACTIVE' then
    select r.metadata into v_old from public.eva_client_relationships r where r.id=p_id and r.empresa_id=p_empresa_id;
    if p_dependent_cpf is null and p_dependent_phone is null
       and v_old ? 'dependentCpfSha256' and v_old ? 'dependentPhone' then
      v_meta:=v_meta||jsonb_build_object('dependentCpfSha256',v_old->'dependentCpfSha256',
        'dependentCpfHint',v_old->'dependentCpfHint','dependentPhone',v_old->'dependentPhone');
    else
      v_contact:=private.eva_dependente_contato_check(p_dependent_cpf,p_dependent_phone);
      if not (v_contact->>'ok')::boolean then
        raise exception using message=v_contact->>'codigo', errcode='22023', detail=v_contact->>'mensagem', hint=v_contact->>'mensagem';
      end if;
      v_meta:=v_meta||jsonb_build_object('dependentCpfSha256',encode(extensions.digest(v_contact->>'cpf','sha256'),'hex'),
        'dependentCpfHint',right(v_contact->>'cpf',2),'dependentPhone',v_contact->>'telefone');
    end if;
  end if;
  v_cmd:=public.eva_command_submit(
    p_empresa_id,'clinic.relationship.upsert','clinic.client_relationship',v_id,p_product_id,
    jsonb_build_object(
      'id',v_id,'title','Relação CLIENT','status',p_status,
      'customerId',p_beneficiary_client_id,
      'metadata',coalesce(p_metadata,'{}'::jsonb)||jsonb_build_object(
        'responsibleClientId',p_responsible_client_id,'beneficiaryClientId',p_beneficiary_client_id,'relationshipType',p_relationship_type
      )
    ),
    'CLINIC_OPERATION',v_id::text,false
  );
  insert into public.eva_client_relationships(
    id,empresa_id,product_id,responsible_client_id,beneficiary_client_id,relationship_type,status,
    valid_until,metadata,created_by,updated_by
  ) values (
    v_id,p_empresa_id,p_product_id,p_responsible_client_id,p_beneficiary_client_id,p_relationship_type,p_status,
    p_valid_until,v_meta,auth.uid(),auth.uid()
  )
  on conflict(id) do update set
    status=excluded.status,valid_until=excluded.valid_until,metadata=excluded.metadata,updated_by=auth.uid(),updated_at=now()
  where public.eva_client_relationships.empresa_id=p_empresa_id
  returning * into v_row;
  if v_row.id is null then raise exception 'Cross-company relationship mutation denied' using errcode='42501'; end if;
  return jsonb_build_object('command',v_cmd->'command','relationship',to_jsonb(v_row),'externalEffects',false);
end;
$function$;
revoke all on function public.eva_clinic_relationship_upsert(uuid, uuid, uuid, uuid, text, text, timestamp with time zone, jsonb, uuid, text, text) from public, anon;
grant execute on function public.eva_clinic_relationship_upsert(uuid, uuid, uuid, uuid, text, text, timestamp with time zone, jsonb, uuid, text, text) to authenticated, service_role;

notify pgrst, 'reload schema';
commit;
