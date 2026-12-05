-- Reconciliação financeira com a LSX: claim incremental e com custo limitado.
--
-- Antes: public.eva_clinic_financial_sync_claim_batch percorria TODOS os vínculos da empresa a
-- cada minuto (asaas-payment-inbox-worker) e calculava a projeção do status de cada um (~2,6 ms).
-- Com ~20 mil pacientes passava dos 60 s do agendador; com ~45 mil, dos 120 s do banco, e o
-- passo da LSX falhava em todo ciclo. Ainda travava (for update) cada vínculo varrido.
--
-- Agora, por chamada, em três faixas e na ordem:
--   1. vínculos com reconciliação aberta (READY, CLAIMED, UNKNOWN vencida);
--   2. vínculos de clientes "tocados" desde a última rodada: private.eva_clinic_financial_sync_touches,
--      gravada por gatilhos onde o estado financeiro do cliente muda (direito do PA, contrato,
--      parcela, período da assinatura, cortesia, degustação, vida pós-paga, dependente e o
--      status.changed). Um pagamento chega à LSX na rodada seguinte, como antes;
--   3. varredura circular com cursor (por client_id, no índice único do vínculo) de no máximo
--      1000 vínculos por chamada, para o que muda só com o tempo (fim da cobertura, carência,
--      fim da cortesia ou da degustação). 45 mil pacientes = uma volta a cada ~45 minutos.
-- A decisão por vínculo é a mesma de antes, linha por linha (só a lista de vínculos mudou).
-- Os gatilhos nunca falham a gravação que os disparou. Sem chamada à LSX, segredo, flag ou cobrança.
begin;

-- ── Fila de "tocados" e cursor ──────────────────────────────────────────────────────────────
create table private.eva_clinic_financial_sync_touches (
  empresa_id uuid not null,
  client_id uuid not null,
  touched_at timestamptz not null default now(),
  primary key (empresa_id, client_id)
);
alter table private.eva_clinic_financial_sync_touches enable row level security;
create policy eva_clinic_financial_sync_touches_no_direct_access on private.eva_clinic_financial_sync_touches
  for all using (false) with check (false);
revoke all on private.eva_clinic_financial_sync_touches from public, anon, authenticated, service_role;

create table private.eva_clinic_financial_sync_cursors (
  empresa_id uuid not null,
  product_id uuid not null,
  after_client_id uuid,
  laps integer not null default 0,
  updated_at timestamptz not null default now(),
  primary key (empresa_id, product_id)
);
alter table private.eva_clinic_financial_sync_cursors enable row level security;
create policy eva_clinic_financial_sync_cursors_no_direct_access on private.eva_clinic_financial_sync_cursors
  for all using (false) with check (false);
revoke all on private.eva_clinic_financial_sync_cursors from public, anon, authenticated, service_role;

-- Marca o cliente para a próxima rodada. Nunca lança: a gravação de origem segue.
create function private.eva_clinic_financial_sync_touch(p_empresa uuid, p_client uuid)
returns void language plpgsql set search_path='' as $$
begin
  if p_empresa is null or p_client is null then return; end if;
  insert into private.eva_clinic_financial_sync_touches(empresa_id, client_id, touched_at)
  values (p_empresa, p_client, pg_catalog.now())
  on conflict (empresa_id, client_id) do update set touched_at = excluded.touched_at;
exception when others then
  raise warning 'eva_clinic_financial_sync_touch: %', sqlstate;
end; $$;
revoke all on function private.eva_clinic_financial_sync_touch(uuid, uuid) from public, anon, authenticated, service_role;

-- Titular, beneficiários das vagas e vidas pós-pagas de um contrato.
create function private.eva_clinic_financial_sync_touch_contract(p_contract uuid)
returns void language plpgsql set search_path='' as $$
declare r record;
begin
  for r in
    select c.empresa_id, c.source_lead_id as client_id from public.eva_finance_contracts c where c.id = p_contract
    union
    select s.empresa_id, s.beneficiary_client_id from private.eva_patient_plan_slots s where s.contract_id = p_contract
    union
    select l.empresa_id, l.beneficiary_client_id from private.eva_finance_postpaid_lives l where l.contract_id = p_contract
  loop
    perform private.eva_clinic_financial_sync_touch(r.empresa_id, r.client_id);
  end loop;
exception when others then
  raise warning 'eva_clinic_financial_sync_touch_contract: %', sqlstate;
end; $$;
revoke all on function private.eva_clinic_financial_sync_touch_contract(uuid) from public, anon, authenticated, service_role;

-- SECURITY DEFINER (justificativa): o gatilho grava a fila private de "tocados" a partir de
-- gravações feitas por papéis diferentes; sem EXECUTE para nenhum papel da API (só o gatilho).
create function private.eva_clinic_financial_sync_touch_trigger()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  begin
    case tg_table_name
      when 'eva_clinic_entitlements' then
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.client_id);
      when 'eva_finance_contracts' then
        perform private.eva_clinic_financial_sync_touch_contract(new.id);
      when 'eva_finance_installments' then
        perform private.eva_clinic_financial_sync_touch_contract(new.contract_id);
      when 'eva_patient_plan_subscription_periods' then
        perform private.eva_clinic_financial_sync_touch_contract(
          (select n.contract_id from public.eva_finance_installments n where n.id = new.installment_id));
      when 'eva_clinic_courtesies', 'eva_clinic_degustacoes' then
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.client_id);
      when 'eva_finance_postpaid_lives' then
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.beneficiary_client_id);
      when 'eva_client_relationships' then
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.beneficiary_client_id);
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.responsible_client_id);
      when 'eva_event_ledger' then
        perform private.eva_clinic_financial_sync_touch(new.empresa_id, new.aggregate_id);
      else null;
    end case;
  exception when others then
    raise warning 'eva_clinic_financial_sync_touch_trigger %: %', tg_table_name, sqlstate;
  end;
  return null;
end; $$;
revoke all on function private.eva_clinic_financial_sync_touch_trigger() from public, anon, authenticated, service_role;

create trigger eva_clinic_financial_sync_touch after insert or update of status, valid_from, valid_until
  on public.eva_clinic_entitlements for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after update of status, cancelled_at
  on public.eva_finance_contracts for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after update of status, due_date
  on public.eva_finance_installments for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after update of status
  on private.eva_patient_plan_subscription_periods for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after insert or update
  on private.eva_clinic_courtesies for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after insert or update
  on private.eva_clinic_degustacoes for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after insert or update
  on private.eva_finance_postpaid_lives for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after insert or update of status, valid_from, valid_until
  on public.eva_client_relationships for each row execute function private.eva_clinic_financial_sync_touch_trigger();
create trigger eva_clinic_financial_sync_touch after insert
  on public.eva_event_ledger for each row when (new.event_type='status.changed' and new.aggregate_type='client')
  execute function private.eva_clinic_financial_sync_touch_trigger();

-- ── Claim em três faixas ────────────────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): como a versão anterior, lê vínculos, identidade e estado
-- financeiro e grava a fila private da reconciliação; só service_role executa e o corpo
-- recusa qualquer outro papel. O corpo do laço é o mesmo de antes, linha por linha; só a lista
-- de vínculos avaliados mudou (antes: todos, em toda chamada).
create or replace function public.eva_clinic_financial_sync_claim_batch(p_empresa_id uuid, p_product_id uuid, p_limit integer DEFAULT 25)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare b public.eva_clinic_provider_bindings; cfg public.eva_clinic_product_config; ip public.eva_identity_profiles;
 q private.eva_clinic_financial_reconciliations; state jsonb; records jsonb:='[]'::jsonb; actor uuid;
 cmd uuid; payload jsonb; holder_cpf text;
 v_budget constant integer:=1000; v_touched uuid[]; v_prio uuid[]; v_sweep uuid[]; v_more uuid[];
 v_after uuid; v_last uuid; v_end boolean:=false; v_done uuid[]:='{}';
begin
 if auth.role() is distinct from 'service_role' then raise exception 'Service role required' using errcode='42501'; end if;
 if p_empresa_id is null or p_product_id is null or p_limit is null or p_limit not between 1 and 25 then
  raise exception 'financial_sync_scope_invalid' using errcode='22023'; end if;
 select config.* into cfg from public.eva_clinic_product_config config
 join public.eva_products product on product.id=config.product_id and product.code='MOBIMEDICAL' and product.status='active'
 join public.crm_empresas company on company.id=config.empresa_id and company.active
 join public.agents agent on agent.id=config.default_agent_id and agent.empresa_id=config.empresa_id
 where config.empresa_id=p_empresa_id and config.product_id=p_product_id and config.provider_key='MOBIMEDICAL'
  and config.enabled and config.effect_mode='ACTIVE';
 if cfg.empresa_id is null then raise exception 'financial_sync_scope_denied' using errcode='42501'; end if;

 -- Faixas 1 e 2: reconciliação aberta e clientes tocados (até 200 tocados por chamada).
 with claimed as (
  delete from private.eva_clinic_financial_sync_touches t
   where (t.empresa_id,t.client_id) in (select x.empresa_id,x.client_id from private.eva_clinic_financial_sync_touches x
     where x.empresa_id=p_empresa_id order by x.touched_at limit 200 for update skip locked)
  returning t.client_id)
 select coalesce(array_agg(client_id),'{}') into v_touched from claimed;
 select coalesce(array_agg(binding.id order by binding.updated_at,binding.id),'{}') into v_prio
  from public.eva_clinic_provider_bindings binding
  where binding.empresa_id=p_empresa_id and binding.product_id=p_product_id and binding.provider_key='MOBIMEDICAL'
   and (binding.client_id=any(v_touched) or binding.id in (select r.binding_id from private.eva_clinic_financial_reconciliations r
     where r.empresa_id=p_empresa_id and r.product_id=p_product_id and r.status in ('READY','CLAIMED','UNKNOWN')
       and (r.status<>'UNKNOWN' or r.next_attempt_at<=now())));

 -- Faixa 3: varredura circular por client_id, no máximo v_budget vínculos por chamada.
 insert into private.eva_clinic_financial_sync_cursors(empresa_id,product_id) values(p_empresa_id,p_product_id)
  on conflict do nothing;
 select c.after_client_id into v_after from private.eva_clinic_financial_sync_cursors c
  where c.empresa_id=p_empresa_id and c.product_id=p_product_id for update;
 select coalesce(array_agg(x.id order by x.client_id),'{}') into v_sweep from (
  select binding.id,binding.client_id from public.eva_clinic_provider_bindings binding
   where binding.empresa_id=p_empresa_id and binding.product_id=p_product_id and binding.provider_key='MOBIMEDICAL'
    and (v_after is null or binding.client_id>v_after)
   order by binding.client_id limit v_budget) x;
 if coalesce(array_length(v_sweep,1),0)<v_budget then
  -- Chegou ao fim da lista. Começou no meio: dá a volta uma vez, até o ponto de partida.
  if v_after is not null then
   select coalesce(array_agg(x.id order by x.client_id),'{}') into v_more from (
    select binding.id,binding.client_id from public.eva_clinic_provider_bindings binding
     where binding.empresa_id=p_empresa_id and binding.product_id=p_product_id and binding.provider_key='MOBIMEDICAL'
      and binding.client_id<=v_after
     order by binding.client_id limit v_budget-coalesce(array_length(v_sweep,1),0)) x;
   v_sweep:=v_sweep||v_more;
   v_end:=coalesce(array_length(v_sweep,1),0)<v_budget;
  else
   v_end:=true;
  end if;
 end if;

 for b in select binding.* from unnest(v_prio||array(select u from unnest(v_sweep) u where u<>all(v_prio))) with ordinality cand(id,ord)
  join public.eva_clinic_provider_bindings binding on binding.id=cand.id
  where private.eva_clinic_financial_binding_owned(binding)
  order by cand.ord for update of binding skip locked
 loop
  exit when jsonb_array_length(records)>=p_limit;
  v_done:=v_done||b.id;
  if b.id=any(v_sweep) then v_last:=b.client_id; end if;
  actor:=null; holder_cpf:=null;
  actor:=private.eva_patient_principal_for_client(b.empresa_id,b.client_id);
  if not coalesce(private.eva_clinic_valid_cpf(private.eva_patient_identity_cpf(actor)),false)
   or encode(extensions.digest(private.eva_patient_identity_cpf(actor),'sha256'),'hex') is distinct from b.provider_client_ref_hash then
   actor:=null; end if;
  if actor is null or not private.eva_patient_principal_mutation_allowed(actor) then continue; end if;
  -- LSX import (20261024270300): stamped on the patient's first paid P.A. click only.
  if b.metadata ? 'importReceiptId' and not (b.metadata ? 'receiptHash') then continue; end if;
  ip:=private.eva_patient_identity_for_scope(actor);
  -- An unresolved native provider mutation must first reconcile through its
  -- own receipt path. A newer queue version cannot blind-retry it.
  if exists(select 1 from private.eva_clinic_financial_syncs pending where pending.empresa_id=b.empresa_id and pending.product_id=b.product_id
   and pending.client_id=b.client_id and pending.status in ('CLAIMED','UNKNOWN')) then continue; end if;
  state:=private.eva_clinic_lsx_status_projection(b.empresa_id,b.product_id,b.client_id);
  if state->>'financialStatus' not in ('PAGANTE','ATRASADO','CANCELADO') or (state->>'contractId' is null and state->>'clinicalAccessReason' is distinct from 'TRIAL_TERMINAL' and coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL') and state->>'clinicalAccessReason' is distinct from 'CLIENT_STATUS_INACTIVE') then continue; end if;
  if state->>'financialStatus'='PAGANTE' and (state->>'providerPlanId' not in ('203','204','206') or state->>'coverageUntil' is null) then continue; end if;
  select * into q from private.eva_clinic_financial_reconciliations where binding_id=b.id and status in ('READY','CLAIMED','UNKNOWN') for update;
  if q.status='UNKNOWN' and q.next_attempt_at>now() then continue; end if;
  if q.id is null then
   if b.metadata->>'financialVersion'=state->>'version' then continue; end if;
   if exists(select 1 from private.eva_clinic_financial_reconciliations where binding_id=b.id and financial_version=state->>'version' and status='VERIFIED') then continue; end if;
   insert into private.eva_clinic_financial_reconciliations(binding_id,empresa_id,product_id,client_id,actor_user_id,provider_patient_id,cpf_sha256,config_sha256,financial_version,financial_state)
   values(b.id,b.empresa_id,b.product_id,b.client_id,actor,b.metadata->>'providerPatientId',b.provider_client_ref_hash,
    private.eva_clinic_trial_config_hash(b.empresa_id,b.product_id),state->>'version',state) returning * into q;
  end if;
  if q.provider_patient_id is distinct from b.metadata->>'providerPatientId' or q.cpf_sha256 is distinct from b.provider_client_ref_hash
   or q.config_sha256 is distinct from private.eva_clinic_trial_config_hash(b.empresa_id,b.product_id) then continue; end if;
  -- Missing holder identity is a prerequisite failure, not an attempted
  -- provider mutation. Keep READY until the dependency is verifiable.
  if q.financial_state->>'role'='dependent' then
   select identity.cpf_digits into holder_cpf from public.eva_finance_contracts contract
    cross join lateral private.eva_patient_identity_for_scope(
     private.eva_patient_principal_for_client(contract.empresa_id,contract.source_lead_id)) identity
    join public.eva_clinic_provider_bindings binding on binding.empresa_id=contract.empresa_id and binding.product_id=q.product_id and binding.client_id=contract.source_lead_id
     and binding.provider_key='MOBIMEDICAL' and private.eva_clinic_financial_binding_owned(binding)
    where contract.id=(q.financial_state->>'contractId')::uuid and contract.empresa_id=q.empresa_id;
   if not coalesce(private.eva_clinic_valid_cpf(holder_cpf),false) then continue; end if;
  end if;
  if q.status='CLAIMED' and q.updated_at>now()-interval '2 minutes' then continue; end if;
  if q.status='CLAIMED' then
   update private.eva_clinic_financial_reconciliations set status='UNKNOWN',updated_at=now() where id=q.id returning * into q;
  end if;
  if q.status='READY' then
   cmd:=gen_random_uuid(); payload:=jsonb_build_object('syncId',q.id,'bindingId',b.id,'financialVersion',q.financial_version,'allowCreate',false);
   insert into public.eva_commands(id,empresa_id,product_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,required_capability,risk_class,external_effect,reason_code,actor_user_id)
   values(cmd,q.empresa_id,q.product_id,'patient.clinic.financial.reconcile','clinic.patient',q.id,'clinic-financial-reconcile:'||q.id,
    payload,'EXECUTED','patient.plan.self','HIGH',true,'SYSTEM_RECONCILIATION',q.actor_user_id);
   insert into public.eva_event_ledger(empresa_id,product_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
   values(q.empresa_id,q.product_id,'clinic.patient',q.id,'patient.clinic.financial.reconcile','SYSTEM_RECONCILIATION',payload,cmd,q.actor_user_id);
   update private.eva_clinic_financial_reconciliations set status='CLAIMED',dispatch_command_id=cmd,updated_at=now() where id=q.id returning * into q;
  end if;
  records:=records||jsonb_build_array(jsonb_build_object('syncId',q.id,'id',q.id,'empresaId',q.empresa_id,'productId',q.product_id,'clientId',q.client_id,
   'version',q.financial_version,'financialVersion',q.financial_version,'status',q.status,'financialStatus',q.financial_state->>'financialStatus',
   'providerPlanId',case when q.financial_state->>'financialStatus'='PAGANTE' then q.financial_state->'providerPlanId' else 'null'::jsonb end,
   'coverageUntil',case when q.financial_state->>'financialStatus'='PAGANTE' then q.financial_state->'coverageUntil' else 'null'::jsonb end,
   'cpf',ip.cpf_digits,'name',ip.display_name,'email',ip.email,'phone',ip.phone,'providerPatientId',q.provider_patient_id,
   'trialId',b.metadata->>'trialId','lsxTag',q.financial_state->>'lsxTag','holderCpf',holder_cpf,'providerBaseUrl',cfg.base_url,'defaultAgentId',cfg.default_agent_id,'allowCreate',false));
 end loop;

 -- Lote cheio: o tocado que ficou sem vez volta para a fila.
 if jsonb_array_length(records)>=p_limit then
  perform private.eva_clinic_financial_sync_touch(p_empresa_id,binding.client_id)
   from public.eva_clinic_provider_bindings binding
   where binding.empresa_id=p_empresa_id and binding.product_id=p_product_id and binding.provider_key='MOBIMEDICAL'
    and binding.client_id=any(v_touched) and binding.id<>all(v_done);
 end if;
 -- Cursor: a próxima chamada continua de onde esta parou; lista inteira varrida recomeça do início.
 update private.eva_clinic_financial_sync_cursors set
   after_client_id=case when jsonb_array_length(records)>=p_limit then coalesce(v_last,after_client_id)
     when v_end then null
     else (select binding.client_id from public.eva_clinic_provider_bindings binding where binding.id=v_sweep[array_length(v_sweep,1)]) end,
   laps=laps+case when jsonb_array_length(records)<p_limit and v_end then 1 else 0 end,updated_at=now()
  where empresa_id=p_empresa_id and product_id=p_product_id;
 return jsonb_build_object('records',records,'externalEffects',false);
end; $function$;
revoke all on function public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer) from public,anon,authenticated;
grant execute on function public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer) to service_role;

-- Tocados sem vínculo nunca saem pela fila: limpeza dos antigos (a varredura cobre o resto).
delete from private.eva_clinic_financial_sync_touches where touched_at<now()-interval '1 day';

notify pgrst,'reload schema';
commit;
