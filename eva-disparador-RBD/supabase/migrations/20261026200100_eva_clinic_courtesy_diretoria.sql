-- Cortesia como plano da Diretoria (dono, 26/10).
--
-- Decisão do dono: a cortesia é um plano que só a Diretoria autoriza (C-Level ativo com
-- org.manage na MobiMedical, private.eva_patient_principal_assert). A Diretoria liga e desliga a
-- cortesia de cada paciente pela EVA (ficha do cliente e lista de clientes v11), com efeito
-- imediato: ligar ativa o paciente na LSX com o plano de cortesia (Individual 203 até o último
-- dia) e libera o pronto atendimento; desligar inativa na LSX e corta o acesso. Pagante e
-- contrato próprio ativo nunca são tocados.
--
-- 1. Uma cortesia ATIVA por vez (antes: uma por cliente para sempre). Desligar encerra a
--    cortesia; ligar de novo cria outra, com seu próprio comando, ledger e direito de PA. A
--    camada financeira e as RPCs de leitura passam a usar a mais recente
--    (private.eva_clinic_courtesy_current).
-- 2. public.eva_clinic_courtesy_set(empresa, clientes, ligar, motivo, dias=30): individual ou
--    em lote (até 100). Idempotente: ligar quem já tem cortesia ATIVA devolve EXISTING;
--    desligar quem não tem devolve ALREADY_OFF. Pagante/atrasado e contrato próprio vivo são
--    SKIPPED. Cada mudança grava comando + evento no eva_event_ledger com quem, quando e o
--    motivo (e o ledger próprio da cortesia). Prazo de 1 a 365 dias.
-- 3. LSX na hora. Os pacientes importados da LSX (20261024270300) não têm CPF em claro na EVA
--    nem o marcador EVA na LSX até o primeiro clique no pronto atendimento, então a
--    reconciliação financeira os pula. Para eles a mudança entra numa fila própria
--    (private.eva_clinic_courtesy_lsx_jobs, um pedido aberto por cliente) que a Edge
--    eva-clinic-courtesy-lsx-sync executa na hora (a tela chama logo após a RPC) e o worker
--    periódico do Asaas/LSX repete (retry e vencimento pela data). Só entra na fila cliente
--    cujo estado financeiro vem da cortesia (billingMode COURTESY): pagante nunca. Os demais
--    vínculos seguem a reconciliação existente, que a mesma Edge dispara na hora.
-- 4. Concessão automática desligada: a importação LSX só marca o paciente como ELIGIBLE e a
--    fila de concessão da importação fica sempre vazia, então o worker da importação não chama
--    mais eva_clinic_courtesy_grant (que continua só service_role, sem nenhum chamador). As
--    cortesias já concedidas (32 importados) continuam como estão.
--
-- SECURITY DEFINER nas RPCs: as tabelas da cortesia e a fila são do schema private (RLS
-- ligada, policy que nega tudo, nenhum GRANT), como em 20261024270200. As RPCs da Diretoria
-- só têm EXECUTE para authenticated e autorizam dentro; as da fila só para service_role e
-- exigem auth.role()='service_role'. Nenhuma chamada ao provedor, segredo, cobrança ou flag
-- é feita aqui.
begin;

-- 1. Uma cortesia ATIVA por cliente e produto; o histórico fica.
drop index private.eva_clinic_courtesies_client_uq;
create unique index eva_clinic_courtesies_active_uq on private.eva_clinic_courtesies(empresa_id,product_id,client_id)
  where status='ATIVA';
create index eva_clinic_courtesies_client_recent_idx on private.eva_clinic_courtesies(empresa_id,product_id,client_id,created_at desc);

-- A cortesia que vale para o cliente: a ATIVA (no máximo uma), senão a mais recente.
create function private.eva_clinic_courtesy_current(p_empresa uuid,p_product uuid,p_client uuid)
returns private.eva_clinic_courtesies language sql stable security definer set search_path='' as $$
  select k.* from private.eva_clinic_courtesies k
  where k.empresa_id=p_empresa and k.product_id=p_product and k.client_id=p_client
  order by (k.status='ATIVA') desc,k.created_at desc,k.closed_at desc nulls first,k.id desc limit 1;
$$;
revoke all on function private.eva_clinic_courtesy_current(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Camada da cortesia no estado financeiro (corpo de 20261025220000), agora pela mais recente.
create or replace function private.eva_patient_plan_financial_state_before_upgrade(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare state jsonb:=private.eva_patient_plan_financial_state_before_courtesy(p_empresa_id,p_product_id,p_client_id);
  k private.eva_clinic_courtesies; v_status text; v_last date; v_contract_at timestamptz;
begin
  -- An own paid or overdue plan, a post-paid life or the staff courtesy governs.
  if state->>'financialStatus' in ('PAGANTE','ATRASADO') then return state; end if;
  k:=private.eva_clinic_courtesy_current(p_empresa_id,p_product_id,p_client_id);
  if k.id is null then return state; end if;
  -- The flag does not end a courtesy: only its date or the owner does.
  v_status:=case when k.status='ATIVA' and k.ends_at<=now() then 'ENCERRADA' else k.status end;
  -- A live own contract (a draft waiting for its first payment) governs when it
  -- predates the courtesy, or once the courtesy has ended.
  if state->>'contractId' is not null and state->>'financialStatus' is distinct from 'CANCELADO' then
    if v_status<>'ATIVA' then return state; end if;
    select c.created_at into v_contract_at from public.eva_finance_contracts c
      where c.id=(state->>'contractId')::uuid and c.empresa_id=p_empresa_id;
    if v_contract_at is null or v_contract_at<=k.starts_at then return state; end if;
  end if;
  v_last:=private.eva_clinic_courtesy_last_day(k.ends_at);
  if v_status='ATIVA' and k.starts_at<=now() then
    -- Without the LSX Individual binding in the catalog the courtesy cannot open the PA.
    if not private.eva_finance_postpaid_provider_plan_bound(p_empresa_id,p_product_id) then return state; end if;
    return jsonb_build_object('role','holder','contractId',null,'financialStatus','PAGANTE','canConsultPaid',true,
      'coverageUntil',k.ends_at,'planCode','CORTESIA_30_DIAS','planLabel','Cortesia até '||to_char(v_last,'DD/MM'),
      'providerPlanId',to_jsonb(203),'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus','ATIVA',
      'courtesyUntil',k.ends_at,'courtesyLastDay',v_last,
      'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','PAGANTE',
        'coverageUntil',k.ends_at,'clientId',p_client_id)::text,'sha256'),'hex'));
  end if;
  -- Ended: CANCELADO so the reconciliation inactivates LSX, which was ACTIVE
  -- during the courtesy. The version mixes in the inner one, so an older
  -- CANCELADO already verified does not hide this change.
  return jsonb_build_object('role',coalesce(state->>'role','holder'),
    'contractId',case when state->>'financialStatus'='CANCELADO' then state->'contractId' else 'null'::jsonb end,
    'financialStatus','CANCELADO','canConsultPaid',false,'coverageUntil',null,'planCode',state->'planCode','providerPlanId',null,
    'billingMode','COURTESY','clinicCourtesyId',k.id,'courtesyStatus',v_status,'courtesyUntil',k.ends_at,'courtesyLastDay',v_last,
    'version',encode(extensions.digest(jsonb_build_object('clinicCourtesyId',k.id,'status','CANCELADO','courtesyStatus',v_status,
      'clientId',p_client_id,'innerVersion',state->>'version')::text,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_patient_plan_financial_state_before_upgrade(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Encerrar grava o motivo também no comando (e no evento do eva_event_ledger).
create or replace function private.eva_clinic_courtesy_finish(k private.eva_clinic_courtesies,p_status text,p_action text,p_reason text)
returns private.eva_clinic_courtesies language plpgsql security definer set search_path='' as $$
declare v_after private.eva_clinic_courtesies; v_command uuid;
begin
  v_command:=private.eva_clinic_courtesy_command(k.empresa_id,k.product_id,k.id,lower(p_action),'CLEVEL_DECISION',
    jsonb_build_object('clientId',k.client_id,'statusAfter',p_status,'reason',btrim(p_reason)));
  update private.eva_clinic_courtesies set status=p_status,ends_at=greatest(starts_at,least(ends_at,now())),
    closed_at=now(),closed_by_user_id=auth.uid(),close_reason=btrim(p_reason)
    where id=k.id returning * into v_after;
  update public.eva_clinic_entitlements set status='EXPIRED',valid_until=greatest(valid_from,least(coalesce(valid_until,now()),now())),updated_at=now()
    where empresa_id=k.empresa_id and source_ref='clinic-courtesy:'||k.id::text and status='ACTIVE';
  perform private.eva_clinic_courtesy_log(k,v_after,p_action,p_reason,v_command);
  return v_after;
end; $$;
revoke all on function private.eva_clinic_courtesy_finish(private.eva_clinic_courtesies,text,text,text) from public,anon,authenticated,service_role;

-- 2. Fila EVA -> LSX da cortesia (só pacientes importados ainda não carimbados).
create table private.eva_clinic_courtesy_lsx_jobs (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete restrict,
  product_id uuid not null references public.eva_products(id) on delete restrict,
  client_id uuid not null references public.crm_leads(id) on delete restrict,
  binding_id uuid not null references public.eva_clinic_provider_bindings(id) on delete restrict,
  courtesy_id uuid references private.eva_clinic_courtesies(id) on delete restrict,
  desired_active boolean not null,
  coverage_until timestamptz,
  financial_version text not null check (financial_version ~ '^[0-9a-f]{64}$'),
  source text not null check (source in ('CLEVEL','SWEEP')),
  requested_by_user_id uuid references auth.users(id),
  status text not null default 'READY' check (status in ('READY','CLAIMED','VERIFIED','FAILED','REVIEW','SUPERSEDED')),
  attempts integer not null default 0 check (attempts>=0),
  next_attempt_at timestamptz not null default now(),
  lease_id uuid,
  last_code text check (last_code is null or last_code ~ '^[a-z0-9_]{1,80}$'),
  created_at timestamptz not null default clock_timestamp(),
  updated_at timestamptz not null default now(),
  check (desired_active=(coverage_until is not null)),
  check (status<>'CLAIMED' or lease_id is not null)
);
create unique index eva_clinic_courtesy_lsx_jobs_one_open on private.eva_clinic_courtesy_lsx_jobs(empresa_id,product_id,client_id)
  where status in ('READY','CLAIMED');
create index eva_clinic_courtesy_lsx_jobs_queue_idx on private.eva_clinic_courtesy_lsx_jobs(empresa_id,product_id,status,next_attempt_at);
create index eva_clinic_courtesy_lsx_jobs_client_idx on private.eva_clinic_courtesy_lsx_jobs(client_id,created_at desc);
create index eva_clinic_courtesy_lsx_jobs_binding_idx on private.eva_clinic_courtesy_lsx_jobs(binding_id);
create index eva_clinic_courtesy_lsx_jobs_courtesy_idx on private.eva_clinic_courtesy_lsx_jobs(courtesy_id);
create index eva_clinic_courtesy_lsx_jobs_requested_by_idx on private.eva_clinic_courtesy_lsx_jobs(requested_by_user_id);
alter table private.eva_clinic_courtesy_lsx_jobs enable row level security;
create policy eva_clinic_courtesy_lsx_jobs_no_direct_access on private.eva_clinic_courtesy_lsx_jobs
  for all using (false) with check (false);
revoke all on private.eva_clinic_courtesy_lsx_jobs from public,anon,authenticated,service_role;

-- O vínculo importado ainda sem o carimbo EVA (a reconciliação o pula até o 1º clique).
create function private.eva_clinic_courtesy_lsx_binding(p_empresa uuid,p_product uuid,p_client uuid)
returns public.eva_clinic_provider_bindings language sql stable security definer set search_path='' as $$
  select b.* from public.eva_clinic_provider_bindings b
  where b.empresa_id=p_empresa and b.product_id=p_product and b.client_id=p_client and b.provider_key='MOBIMEDICAL'
    and b.metadata ? 'importReceiptId' and not (b.metadata ? 'receiptHash')
    and private.eva_clinic_financial_binding_owned(b)
  order by b.updated_at desc,b.id limit 1;
$$;
revoke all on function private.eva_clinic_courtesy_lsx_binding(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Põe o cliente na fila da LSX quando o estado dele vem da cortesia. Devolve o caminho:
-- QUEUED (fila da cortesia), IN_SYNC, RECONCILIATION (vínculo da reconciliação existente),
-- NO_BINDING (ativa na LSX no primeiro pronto atendimento) ou NOT_GOVERNED (plano próprio).
create function private.eva_clinic_courtesy_lsx_enqueue(p_empresa uuid,p_product uuid,p_client uuid,p_source text,p_actor uuid)
returns text language plpgsql security definer set search_path='' as $$
declare st jsonb:=private.eva_patient_plan_financial_state(p_empresa,p_product,p_client);
  b public.eva_clinic_provider_bindings; v_active boolean; v_open private.eva_clinic_courtesy_lsx_jobs;
  v_last private.eva_clinic_courtesy_lsx_jobs;
begin
  -- Only the Diretoria courtesy governs (the staff benefit is COURTESY too, without clinicCourtesyId).
  if st->>'billingMode' is distinct from 'COURTESY' or st->>'clinicCourtesyId' is null
    or st->>'financialStatus' not in ('PAGANTE','CANCELADO') then
    return 'NOT_GOVERNED'; end if;
  b:=private.eva_clinic_courtesy_lsx_binding(p_empresa,p_product,p_client);
  if b.id is null then
    return case when exists(select 1 from public.eva_clinic_provider_bindings x where x.empresa_id=p_empresa and x.product_id=p_product
      and x.client_id=p_client and x.provider_key='MOBIMEDICAL' and private.eva_clinic_financial_binding_owned(x))
      then 'RECONCILIATION' else 'NO_BINDING' end;
  end if;
  v_active:=st->>'financialStatus'='PAGANTE';
  select * into v_open from private.eva_clinic_courtesy_lsx_jobs
    where empresa_id=p_empresa and product_id=p_product and client_id=p_client and status in ('READY','CLAIMED') for update;
  if v_open.id is not null and v_open.financial_version=st->>'version' and v_open.binding_id=b.id then return 'QUEUED'; end if;
  if v_open.id is null and p_source='SWEEP' then
    select * into v_last from private.eva_clinic_courtesy_lsx_jobs where client_id=p_client and empresa_id=p_empresa
      and product_id=p_product order by created_at desc,id desc limit 1;
    if v_last.status='VERIFIED' and v_last.financial_version=st->>'version' then return 'IN_SYNC'; end if;
  end if;
  update private.eva_clinic_courtesy_lsx_jobs set status='SUPERSEDED',last_code='superseded_by_newer_state',updated_at=now()
    where id=v_open.id;
  insert into private.eva_clinic_courtesy_lsx_jobs(empresa_id,product_id,client_id,binding_id,courtesy_id,desired_active,
    coverage_until,financial_version,source,requested_by_user_id)
  values(p_empresa,p_product,p_client,b.id,nullif(st->>'clinicCourtesyId','')::uuid,v_active,
    case when v_active then (st->>'coverageUntil')::timestamptz end,st->>'version',p_source,p_actor);
  return 'QUEUED';
end; $$;
revoke all on function private.eva_clinic_courtesy_lsx_enqueue(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;

-- Situação na LSX como a Diretoria vê (último pedido da fila).
create function private.eva_clinic_courtesy_lsx_view(p_empresa uuid,p_product uuid,p_client uuid)
returns jsonb language sql stable security definer set search_path='' as $$
  select jsonb_build_object('status',j.status,'active',j.desired_active,'code',j.last_code,'attempts',j.attempts,'updatedAt',j.updated_at)
  from private.eva_clinic_courtesy_lsx_jobs j
  where j.empresa_id=p_empresa and j.product_id=p_product and j.client_id=p_client and j.status<>'SUPERSEDED'
  order by j.created_at desc,j.id desc limit 1;
$$;
revoke all on function private.eva_clinic_courtesy_lsx_view(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- Evento canônico do contrato da coordenação (seções 3 e 8): aggregate_type='client',
-- aggregate_id = crm_leads.id, sem dado pessoal em texto. Devolve o id para o causation_id
-- do status.changed (gravado só por private.eva_client_status_record_change).
create function private.eva_clinic_courtesy_canonical_event(p_empresa uuid,p_product uuid,p_client uuid,p_event text,p_payload jsonb)
returns uuid language sql security definer set search_path='' as $$
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(p_empresa,p_product,'client',p_client,p_event,'CLEVEL_DECISION',
    jsonb_build_object('empresa_id',p_empresa,'client_id',p_client,'actor',auth.uid(),'source','diretoria')||p_payload,auth.uid())
  returning id;
$$;
revoke all on function private.eva_clinic_courtesy_canonical_event(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated,service_role;

-- Diretoria: liga a cortesia de 1 a 100 clientes, ou desliga a de um cliente por vez (o
-- contrato da coordenação proíbe revogar em lote: o dono revisa um a um).
create function public.eva_clinic_courtesy_set(p_empresa uuid,p_client_ids uuid[],p_enabled boolean,p_reason text,p_days integer default 30)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_product uuid:=private.eva_patient_principal_assert(p_empresa); v_client uuid; l public.crm_leads;
  k private.eva_clinic_courtesies; st jsonb; v_id uuid; v_command uuid; v_ends timestamptz; v_outcome text; v_skip text;
  v_lsx text; v_results jsonb:='[]'::jsonb; v_queued integer:=0; v_before text; v_event uuid;
begin
  perform private.eva_clinic_courtesy_reason(p_reason);
  if p_enabled is null then raise exception 'clinic_courtesy_action_required' using errcode='22023'; end if;
  if coalesce(cardinality(p_client_ids),0) not between 1 and 100 or array_position(p_client_ids,null) is not null then
    raise exception 'clinic_courtesy_clients_invalid' using errcode='22023'; end if;
  if not p_enabled and cardinality(p_client_ids)>1 then
    raise exception 'clinic_courtesy_batch_revoke_forbidden' using errcode='22023'; end if;
  if p_enabled then
    if p_days is null or p_days not between 1 and 365 then raise exception 'clinic_courtesy_days_invalid' using errcode='22023'; end if;
    if not private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy') then
      raise exception 'clinic_courtesy_disabled' using errcode='42501'; end if;
  end if;
  for v_client in select distinct x from unnest(p_client_ids) x order by x loop
    v_outcome:=null; v_skip:=null; v_lsx:=null;
    select * into l from public.crm_leads where id=v_client and empresa_id=p_empresa;
    if l.id is null then
      v_results:=v_results||jsonb_build_array(jsonb_build_object('clientId',v_client,'outcome','NOT_FOUND'));
      continue;
    end if;
    perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('clinic-courtesy:'||v_client::text,0));
    k:=private.eva_clinic_courtesy_current(p_empresa,v_product,v_client);
    v_before:=public.eva_client_status_resolve(p_empresa,v_client)->>'status';
    if p_enabled then
      if k.status='ATIVA' and k.ends_at>now() then
        v_outcome:='EXISTING';
      else
        -- A courtesy whose date passed is persisted as ended before the new one.
        if k.status='ATIVA' then
          k:=private.eva_clinic_courtesy_finish(k,'ENCERRADA','CLOSE','Prazo da cortesia terminou antes da nova concessão');
        end if;
        st:=private.eva_patient_plan_financial_state(p_empresa,v_product,v_client);
        if st->>'financialStatus' in ('PAGANTE','ATRASADO') then
          v_outcome:='SKIPPED'; v_skip:='ALREADY_'||(st->>'financialStatus');
        elsif st->>'contractId' is not null and st->>'financialStatus' is distinct from 'CANCELADO' then
          v_outcome:='SKIPPED'; v_skip:='ALREADY_PENDING_CONTRACT';
        else
          v_id:=gen_random_uuid();
          v_ends:=private.eva_clinic_courtesy_end_from_today(p_days);
          v_command:=private.eva_clinic_courtesy_command(p_empresa,v_product,v_id,'grant','CLEVEL_DECISION',
            jsonb_build_object('clientId',v_client,'days',p_days,'endsAt',v_ends,'grantedVia','CLEVEL','reason',btrim(p_reason)));
          insert into private.eva_clinic_courtesies(id,empresa_id,product_id,client_id,ends_at,reason,granted_via,granted_by_user_id,grant_command_id)
          values(v_id,p_empresa,v_product,v_client,v_ends,btrim(p_reason),'CLEVEL',auth.uid(),v_command)
          returning * into k;
          insert into public.eva_clinic_entitlements(empresa_id,product_id,client_id,entitlement_type,status,remaining_uses,
            valid_from,valid_until,source_ref,metadata)
          values(p_empresa,v_product,v_client,'PA','ACTIVE',null,k.starts_at,k.ends_at,'clinic-courtesy:'||k.id::text,
            jsonb_build_object('clinicCourtesyId',k.id));
          perform private.eva_clinic_courtesy_log(null::private.eva_clinic_courtesies,k,'GRANT',p_reason,v_command);
          v_outcome:='GRANTED';
        end if;
      end if;
    else
      if k.status='ATIVA' then
        k:=private.eva_clinic_courtesy_finish(k,'ENCERRADA','CLOSE',p_reason);
        v_outcome:='REVOKED';
      else
        v_outcome:='ALREADY_OFF';
      end if;
    end if;
    if v_outcome in ('GRANTED','REVOKED') then
      v_event:=private.eva_clinic_courtesy_canonical_event(p_empresa,v_product,v_client,
        case when v_outcome='GRANTED' then 'courtesy.granted' else 'courtesy.revoked' end,
        jsonb_build_object('courtesy_id',k.id,'ends_at',k.ends_at));
      perform private.eva_client_status_record_change(p_empresa,v_client,v_before,v_event,'diretoria');
    end if;
    if v_outcome<>'SKIPPED' then
      v_lsx:=private.eva_clinic_courtesy_lsx_enqueue(p_empresa,v_product,v_client,'CLEVEL',auth.uid());
      if v_lsx='QUEUED' then v_queued:=v_queued+1; end if;
    end if;
    v_results:=v_results||jsonb_build_array(jsonb_build_object('clientId',v_client,'outcome',v_outcome,'skipReason',v_skip,
      'lsx',v_lsx,'courtesy',case when k.id is null then null else private.eva_clinic_courtesy_view(k) end));
  end loop;
  return jsonb_build_object('enabled',p_enabled,'results',v_results,'lsxQueued',v_queued,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_set(uuid,uuid[],boolean,text,integer) to authenticated;

-- Leitura da Diretoria: lista (por clientes, ou a cortesia atual de cada cliente).
create or replace function public.eva_clinic_courtesy_list(p_empresa uuid,p_client_ids uuid[] default null)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'clients','[]'::jsonb,'externalEffects',false);
  end;
  if coalesce(cardinality(p_client_ids),0)>500 then raise exception 'clinic_courtesy_list_too_large' using errcode='22023'; end if;
  if p_client_ids is null then
    return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
      'clients',coalesce((select jsonb_agg(q.item order by q.ends_at,q.id) from (
          select private.eva_clinic_courtesy_view(k)||jsonb_build_object('name',coalesce(l.contact_name,'Paciente'),
            'cpfMasked',private.eva_clinic_courtesy_cpf_masked(p_empresa,k.client_id)) as item,k.ends_at,k.id
          from (select distinct on (c.client_id) c.* from private.eva_clinic_courtesies c
                where c.empresa_id=p_empresa and c.product_id=v_product order by c.client_id,(c.status='ATIVA') desc,c.created_at desc,c.closed_at desc nulls first,c.id desc) k
          join public.crm_leads l on l.id=k.client_id
          order by k.ends_at,k.id limit 2000) q),'[]'::jsonb),'externalEffects',false);
  end if;
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
    'clients',coalesce((select jsonb_agg(jsonb_build_object('clientId',l.id,
        'financialStatus',st.s->>'financialStatus','billingMode',st.s->>'billingMode',
        'courtesyGoverns',k.id is not null and st.s->>'clinicCourtesyId' is not distinct from k.id::text,
        'courtesy',case when k.id is null then null else private.eva_clinic_courtesy_view(k) end,
        'lsx',private.eva_clinic_courtesy_lsx_view(p_empresa,v_product,l.id)) order by l.id)
      from public.crm_leads l
      left join lateral private.eva_clinic_courtesy_current(p_empresa,v_product,l.id) k on true
      cross join lateral (select private.eva_patient_plan_financial_state(p_empresa,v_product,l.id) s) st
      where l.empresa_id=p_empresa and l.id=any(p_client_ids)),'[]'::jsonb),'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_list(uuid,uuid[]) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_list(uuid,uuid[]) to authenticated;

-- Ficha do cliente: cortesia atual, situação na LSX e histórico de todas as concessões.
create or replace function public.eva_clinic_courtesy_client(p_empresa uuid,p_client_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid; k private.eva_clinic_courtesies; st jsonb;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'externalEffects',false);
  end;
  if not exists(select 1 from public.crm_leads where id=p_client_id and empresa_id=p_empresa) then
    return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
      'courtesy',null,'externalEffects',false);
  end if;
  k:=private.eva_clinic_courtesy_current(p_empresa,v_product,p_client_id);
  st:=private.eva_patient_plan_financial_state(p_empresa,v_product,p_client_id);
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
    'courtesy',case when k.id is null then null
      else private.eva_clinic_courtesy_view(k)||jsonb_build_object('cpfMasked',private.eva_clinic_courtesy_cpf_masked(p_empresa,k.client_id)) end,
    'financialStatus',st->>'financialStatus',
    'ownPlan',st->>'financialStatus' in ('PAGANTE','ATRASADO') and (st->>'clinicCourtesyId') is distinct from k.id::text,
    'lsx',private.eva_clinic_courtesy_lsx_view(p_empresa,v_product,p_client_id),
    'history',coalesce((select jsonb_agg(jsonb_build_object('action',g.action,'statusAfter',g.status_after,
        'endsAtAfter',g.ends_at_after,'reason',g.reason,'occurredAt',g.occurred_at) order by g.occurred_at,g.id)
      from private.eva_clinic_courtesy_ledger g where g.empresa_id=p_empresa and g.product_id=v_product and g.client_id=p_client_id),'[]'::jsonb),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_client(uuid,uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_client(uuid,uuid) to authenticated;

-- Diretoria: os pacientes importados da LSX, para a ação em lote.
create function public.eva_clinic_courtesy_imported(p_empresa uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_product uuid;
begin
  begin
    v_product:=private.eva_patient_principal_assert(p_empresa);
  exception when insufficient_privilege then
    return jsonb_build_object('allowed',false,'clients','[]'::jsonb,'externalEffects',false);
  end;
  return jsonb_build_object('allowed',true,'enabled',private.eva_patient_plan_flag(p_empresa,'eva.clinic_courtesy'),
    'clients',coalesce((select jsonb_agg(jsonb_build_object('clientId',r.client_id,'name',coalesce(l.contact_name,'Paciente'),
        'importCourtesyStatus',r.courtesy_status,
        'financialStatus',st.s->>'financialStatus','billingMode',st.s->>'billingMode',
        'courtesyGoverns',k.id is not null and st.s->>'clinicCourtesyId' is not distinct from k.id::text,
        'courtesy',case when k.id is null then null else private.eva_clinic_courtesy_view(k) end,
        'lsx',private.eva_clinic_courtesy_lsx_view(p_empresa,v_product,r.client_id)) order by l.contact_name,r.client_id)
      from (select * from private.eva_clinic_lsx_import_patients p
            where p.empresa_id=p_empresa and p.product_id=v_product and p.status='IMPORTED' and p.client_id is not null
            order by p.first_imported_at,p.id limit 500) r
      join public.crm_leads l on l.id=r.client_id
      left join lateral private.eva_clinic_courtesy_current(p_empresa,v_product,r.client_id) k on true
      cross join lateral (select private.eva_patient_plan_financial_state(p_empresa,v_product,r.client_id) s) st),'[]'::jsonb),
    'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_imported(uuid) from public,anon,service_role;
grant execute on function public.eva_clinic_courtesy_imported(uuid) to authenticated;

-- Worker (service_role): pega até p_limit pedidos. Antes, enfileira (SWEEP) quem foi ativado
-- na LSX por esta fila e cujo estado mudou sozinho (a cortesia venceu pela data).
create function public.eva_clinic_courtesy_lsx_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 10)
returns jsonb language plpgsql security definer set search_path='' as $$
declare cfg public.eva_clinic_product_config; j private.eva_clinic_courtesy_lsx_jobs; st jsonb;
  b public.eva_clinic_provider_bindings; v_active boolean; v_lease uuid; records jsonb:='[]'::jsonb; v_skipped integer:=0;
  v_sweep record;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
    raise exception 'clinic_courtesy_lsx_scope_invalid' using errcode='22023'; end if;
  select config.* into cfg from public.eva_clinic_product_config config
    join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
    join public.crm_empresas company on company.id=config.empresa_id and company.active
    where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL'
      and config.enabled and config.effect_mode='ACTIVE';
  if cfg.empresa_id is null then raise exception 'clinic_courtesy_lsx_scope_denied' using errcode='42501'; end if;
  for v_sweep in
    select x.client_id from (
      select distinct on (q.client_id) q.client_id,q.status,q.desired_active,q.financial_version
      from private.eva_clinic_courtesy_lsx_jobs q where q.empresa_id=p_empresa_id and q.product_id=p_product_id
      order by q.client_id,q.created_at desc,q.id desc) x
    where x.status='VERIFIED' and x.desired_active
      and private.eva_patient_plan_financial_state(p_empresa_id,p_product_id,x.client_id)->>'version' is distinct from x.financial_version
  loop
    perform private.eva_clinic_courtesy_lsx_enqueue(p_empresa_id,p_product_id,v_sweep.client_id,'SWEEP',null);
  end loop;
  for j in select q.* from private.eva_clinic_courtesy_lsx_jobs q
    where q.empresa_id=p_empresa_id and q.product_id=p_product_id
      and ((q.status='READY' and q.next_attempt_at<=now()) or (q.status='CLAIMED' and q.updated_at<now()-interval '2 minutes'))
    order by q.next_attempt_at,q.id for update skip locked
  loop
    exit when jsonb_array_length(records)>=p_limit;
    st:=private.eva_patient_plan_financial_state(j.empresa_id,j.product_id,j.client_id);
    b:=private.eva_clinic_courtesy_lsx_binding(j.empresa_id,j.product_id,j.client_id);
    -- An own plan now governs, or the binding was stamped (the reconciliation owns it now).
    if st->>'billingMode' is distinct from 'COURTESY' or st->>'clinicCourtesyId' is null
      or st->>'financialStatus' not in ('PAGANTE','CANCELADO') or b.id is distinct from j.binding_id then
      update private.eva_clinic_courtesy_lsx_jobs set status='SUPERSEDED',
        last_code=case when b.id is distinct from j.binding_id then 'binding_changed' else 'not_governed' end,updated_at=now()
        where id=j.id;
      v_skipped:=v_skipped+1;
      continue;
    end if;
    v_active:=st->>'financialStatus'='PAGANTE';
    v_lease:=gen_random_uuid();
    update private.eva_clinic_courtesy_lsx_jobs set status='CLAIMED',lease_id=v_lease,attempts=attempts+1,
      desired_active=v_active,coverage_until=case when v_active then (st->>'coverageUntil')::timestamptz end,
      financial_version=st->>'version',courtesy_id=nullif(st->>'clinicCourtesyId','')::uuid,updated_at=now()
      where id=j.id returning * into j;
    records:=records||jsonb_build_array(jsonb_build_object('jobId',j.id,'leaseId',v_lease,'clientId',j.client_id,
      'providerPatientId',b.metadata->>'providerPatientId','cpfSha256',b.provider_client_ref_hash,
      'active',j.desired_active,'providerPlanId',case when j.desired_active then st->'providerPlanId' else 'null'::jsonb end,
      'coverageUntil',j.coverage_until,'version',j.financial_version));
  end loop;
  return jsonb_build_object('records',records,'skipped',v_skipped,'providerBaseUrl',cfg.base_url,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_courtesy_lsx_claim(uuid,uuid,integer) to service_role;

-- Worker (service_role): resultado de um pedido. RETRY volta à fila com espera de 1 min a 6 h
-- (8 tentativas); VERIFIED, FAILED e REVIEW encerram. Evento sem dado pessoal no ledger.
create function public.eva_clinic_courtesy_lsx_finish(p_job_id uuid,p_lease_id uuid,p_outcome text,p_code text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare j private.eva_clinic_courtesy_lsx_jobs; v_status text;
begin
  if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
  if p_outcome is null or p_outcome not in ('VERIFIED','RETRY','FAILED','REVIEW')
    or p_code is null or p_code !~ '^[a-z0-9_]{1,80}$' then
    raise exception 'clinic_courtesy_lsx_finish_invalid' using errcode='22023'; end if;
  select * into j from private.eva_clinic_courtesy_lsx_jobs where id=p_job_id for update;
  if j.id is null then raise exception 'clinic_courtesy_lsx_job_not_found' using errcode='42501'; end if;
  if j.status<>'CLAIMED' or j.lease_id is distinct from p_lease_id then
    return jsonb_build_object('jobId',j.id,'status',j.status,'replayed',true,'externalEffects',false);
  end if;
  v_status:=case when p_outcome='RETRY' and j.attempts>=8 then 'FAILED' when p_outcome='RETRY' then 'READY' else p_outcome end;
  update private.eva_clinic_courtesy_lsx_jobs set status=v_status,last_code=p_code,
    next_attempt_at=case when v_status='READY' then now()+least(interval '1 minute'*power(2,least(j.attempts-1,9)),interval '6 hours') else next_attempt_at end,
    updated_at=now()
    where id=j.id returning * into j;
  insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id)
  values(j.empresa_id,j.product_id,'clinic.courtesy.lsx',j.id,'patient.clinic.courtesy.lsx.'||lower(v_status),
    case when j.source='CLEVEL' then 'CLEVEL_DECISION' else 'SYSTEM_RECONCILIATION' end,
    jsonb_build_object('jobId',j.id,'clientId',j.client_id,'courtesyId',j.courtesy_id,'active',j.desired_active,
      'status',v_status,'code',p_code,'attempts',j.attempts,'source',j.source),
    j.requested_by_user_id);
  return jsonb_build_object('jobId',j.id,'status',j.status,'replayed',false,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_courtesy_lsx_finish(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.eva_clinic_courtesy_lsx_finish(uuid,uuid,text,text) to service_role;

-- 4. Sem concessão automática: a importação só marca ELIGIBLE.
do $$
declare c text;
begin
  for c in select conname from pg_catalog.pg_constraint where conrelid='private.eva_clinic_lsx_import_patients'::regclass
    and contype='c' and pg_catalog.pg_get_constraintdef(oid) like '%NOT_REQUIRED%' loop
    execute format('alter table private.eva_clinic_lsx_import_patients drop constraint %I',c);
  end loop;
end $$;
alter table private.eva_clinic_lsx_import_patients add constraint eva_clinic_lsx_import_patients_courtesy_status_check
  check (courtesy_status in ('NOT_REQUIRED','PENDING','GRANTED','ELIGIBLE'));
update private.eva_clinic_lsx_import_patients set courtesy_status='ELIGIBLE',courtesy_next_attempt_at=null,updated_at=now()
  where courtesy_status='PENDING';

create function private.eva_clinic_courtesy_diretoria_patch(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
  select * into strict b from pg_catalog.pg_proc where oid=p_target;
  d:=pg_catalog.pg_get_functiondef(p_target);
  if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
    raise exception 'clinic_courtesy_definition_mismatch: %',p_target; end if;
  execute replace(d,p_old,p_new);
  select * into strict a from pg_catalog.pg_proc where oid=p_target;
  if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
  or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
  or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
    raise exception 'clinic_courtesy_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_clinic_courtesy_diretoria_patch(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_clinic_courtesy_diretoria_patch('private.eva_clinic_lsx_import_one(private.eva_clinic_lsx_import_runs,jsonb)',
 $old$courtesy_status='PENDING',courtesy_next_attempt_at=now()$old$,
 $new$courtesy_status='ELIGIBLE',courtesy_next_attempt_at=null$new$);

-- Encerrar, converter e estender pela ficha também levam a mudança à LSX na hora.
select private.eva_clinic_courtesy_diretoria_patch('public.eva_clinic_courtesy_close(uuid,uuid,text,text)',
 $old$  k:=private.eva_clinic_courtesy_finish(k,p_outcome,'CLOSE',p_reason);$old$,
 $new$  declare v_before text:=public.eva_client_status_resolve(p_empresa,k.client_id)->>'status'; begin
  k:=private.eva_clinic_courtesy_finish(k,p_outcome,'CLOSE',p_reason);
  perform private.eva_client_status_record_change(p_empresa,k.client_id,v_before,
    private.eva_clinic_courtesy_canonical_event(p_empresa,v_product,k.client_id,'courtesy.revoked',
      jsonb_build_object('courtesy_id',k.id,'ends_at',k.ends_at)),'diretoria');
  end;
  perform private.eva_clinic_courtesy_lsx_enqueue(p_empresa,v_product,k.client_id,'CLEVEL',auth.uid());$new$);
select private.eva_clinic_courtesy_diretoria_patch('public.eva_clinic_courtesy_convert(uuid,uuid,text)',
 $old$  k:=private.eva_clinic_courtesy_finish(k,'CONVERTIDA','CONVERT',p_reason);$old$,
 $new$  declare v_before text:=public.eva_client_status_resolve(p_empresa,k.client_id)->>'status'; begin
  k:=private.eva_clinic_courtesy_finish(k,'CONVERTIDA','CONVERT',p_reason);
  perform private.eva_client_status_record_change(p_empresa,k.client_id,v_before,
    private.eva_clinic_courtesy_canonical_event(p_empresa,v_product,k.client_id,'courtesy.revoked',
      jsonb_build_object('courtesy_id',k.id,'ends_at',k.ends_at,'converted',true)),'diretoria');
  end;
  perform private.eva_clinic_courtesy_lsx_enqueue(p_empresa,v_product,k.client_id,'CLEVEL',auth.uid());$new$);
select private.eva_clinic_courtesy_diretoria_patch('public.eva_clinic_courtesy_extend(uuid,uuid,integer,text)',
 $old$  perform private.eva_clinic_courtesy_log(k,v_after,'EXTEND',p_reason,v_command);$old$,
 $new$  perform private.eva_clinic_courtesy_log(k,v_after,'EXTEND',p_reason,v_command);
  perform private.eva_clinic_courtesy_lsx_enqueue(p_empresa,v_product,k.client_id,'CLEVEL',auth.uid());$new$);

drop function private.eva_clinic_courtesy_diretoria_patch(regprocedure,text,text);

-- Backfill (seção 8): as cortesias que já existem (os 32 importados) ganham o
-- courtesy.granted, e as encerradas o courtesy.revoked, na data em que aconteceram. Só
-- ids e datas; idempotente pelo courtesy_id.
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id,occurred_at)
select k.empresa_id,k.product_id,'client',k.client_id,'courtesy.granted',
  case when k.granted_via='CLEVEL' then 'CLEVEL_DECISION' else 'WORKFLOW_AUTOMATION' end,
  jsonb_build_object('empresa_id',k.empresa_id,'client_id',k.client_id,'actor',k.granted_by_user_id,
    'source',case when k.granted_via='CLEVEL' then 'diretoria' else 'lsx_import' end,'backfill',true,
    'courtesy_id',k.id,'ends_at',k.ends_at),
  k.granted_by_user_id,k.starts_at
from private.eva_clinic_courtesies k
where not exists(select 1 from public.eva_event_ledger e where e.empresa_id=k.empresa_id and e.aggregate_type='client'
  and e.aggregate_id=k.client_id and e.event_type='courtesy.granted' and e.payload->>'courtesy_id'=k.id::text);
insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,actor_user_id,occurred_at)
select k.empresa_id,k.product_id,'client',k.client_id,'courtesy.revoked','CLEVEL_DECISION',
  jsonb_build_object('empresa_id',k.empresa_id,'client_id',k.client_id,'actor',k.closed_by_user_id,'source','diretoria',
    'backfill',true,'courtesy_id',k.id,'ends_at',k.ends_at),
  k.closed_by_user_id,k.closed_at
from private.eva_clinic_courtesies k
where k.closed_at is not null and not exists(select 1 from public.eva_event_ledger e where e.empresa_id=k.empresa_id
  and e.aggregate_type='client' and e.aggregate_id=k.client_id and e.event_type='courtesy.revoked'
  and e.payload->>'courtesy_id'=k.id::text);

-- A fila de concessão da importação fica sempre vazia (mesma assinatura e GRANT).
create or replace function public.eva_clinic_lsx_import_courtesy_claim(p_empresa_id uuid,p_product_id uuid,p_limit integer default 25)
returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 50 then
  raise exception 'lsx_import_scope_invalid' using errcode='22023'; end if;
 -- 20261026200100: a cortesia só é concedida pela Diretoria (eva_clinic_courtesy_set).
 return jsonb_build_object('records','[]'::jsonb,'externalEffects',false);
end; $$;
revoke all on function public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_lsx_import_courtesy_claim(uuid,uuid,integer) to service_role;

notify pgrst,'reload schema';
commit;
