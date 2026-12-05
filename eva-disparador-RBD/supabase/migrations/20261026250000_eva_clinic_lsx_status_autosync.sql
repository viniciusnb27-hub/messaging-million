-- eva_clinic_lsx_status_autosync_20261026: o status do cliente controla o acesso na LSX.
--
-- Decisão do dono (26/10): quando o status do cliente muda na EVA, a LSX segue sozinha em poucos
-- minutos (ativa/inativa, troca plano e tag). Não há worker novo: a reconciliação financeira
-- existente (eva_clinic_financial_sync_claim_batch/complete, rodada pelo
-- asaas-payment-inbox-worker a cada 60 s, clinic-financial-sync-worker.ts com
-- EVA_CLINIC_SUSPENSION_MODE) já faz o efeito na LSX de forma idempotente (estado absoluto,
-- unique(binding_id,financial_version)), com retry espaçado (20261019230300), comando e recibo no
-- eva_event_ledger e item C-Level quando a LSX recusa (403) ou a sync fica UNKNOWN.
--
-- O que muda: a projeção que a reconciliação lê (private.eva_clinic_access_projection) passa por
-- private.eva_clinic_lsx_status_projection, que cruza o estado financeiro com o status único do
-- cliente (public.eva_client_status, frente Cortesia, 20261026200000; mapa
-- private.eva_client_status_lsx_map). Ativo ou inativo vem só do mapa (contrato integrado, #807);
-- esta camada não decide. O status só pode SEGURAR uma mudança ou pedir uma inativação:
--   * status ativo no mapa (PAGANTE, CORTESIA, DEGUSTACAO, DEPENDENTE, INADIMPLENTE na carência)
--     com estado financeiro PAGANTE: segue (ativa; plano e tags do estado: contrato 203/204/206,
--     cortesia 203; syncClinicFinancialPlan troca as tags gerenciadas);
--   * status inativo no mapa (SUSPENSO, CANCELADO, OPORTUNIDADE) com estado ATRASADO/CANCELADO:
--     segue (inativa);
--   * status inativo sem estado de cobrança (degustação ou cortesia encerrada, OPORTUNIDADE):
--     CANCELADO sintético (clinicalAccessReason CLIENT_STATUS_INACTIVE), que o claim aceita sem
--     contrato: inativa;
--   * INADIMPLENTE com estado ATRASADO: HOLD, a LSX fica como está durante a carência (quem decide
--     o fim da carência e a passagem a SUSPENSO é a função de status);
--   * DEPENDENTE segue o status do titular (detail.holder_client_id);
--   * consulta grátis encerrada (TRIAL_TERMINAL) segue como hoje;
--   * qualquer divergência (status inativo com financeiro PAGANTE, ou status ativo com financeiro
--     de inativação fora da carência) ou status ausente: HOLD e item em eva_data_quality_issues.
--     Assim um pagante em dia nunca é inativado por esta camada.
-- HOLD devolve financialStatus 'HOLD', que o claim já pula (não está em PAGANTE/ATRASADO/
-- CANCELADO): nenhum pedido novo, nenhum retry de inativação antiga.
--
-- Tudo atrás do flag por empresa eva.lsx_status_autoapply (padrão false): desligado, a
-- projeção devolve exatamente o estado de hoje. Sem Edge nova, sem secret, sem chamada à LSX
-- aqui. Um status.changed no eva_event_ledger (aggregate_type 'client') adianta o retry da sync
-- UNKNOWN do cliente. O painel de saúde (private.eva_system_health_signals) ganha os itens
-- críticos lsx:refused (LSX recusou ativar/inativar) e lsx:status_conflict.
-- Fora daqui: ativar DEGUSTACAO no plano 207 pela reconciliação exige o worker aceitar 207
-- (hoje 203/204/206); a degustação segue ativada pelo pronto atendimento (fluxo TRIAL).
--
-- SECURITY DEFINER nas funções novas: leem tabelas do schema private (flags, mapa) e gravam
-- eva_data_quality_issues de dentro do claim, que já é DEFINER e service_role. Nenhuma tem
-- EXECUTE para anon, authenticated ou service_role; search_path vazio.

begin;

insert into private.eva_feature_flag_defaults(flag_key,enabled)
values('eva.lsx_status_autoapply',false)
on conflict(flag_key) do nothing;

-- Status do cliente pela função única (chamada dinâmica: ela pode chegar depois desta migration).
-- Sem a função, sem linha ou com erro: null (a projeção segura a mudança).
create function private.eva_clinic_lsx_client_status(p_empresa_id uuid,p_client_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_status text; v_detail jsonb;
begin
 if p_empresa_id is null or p_client_id is null
  or to_regprocedure('public.eva_client_status(uuid,uuid[])') is null then return null; end if;
 begin
  execute 'select s.status,s.detail from public.eva_client_status($1,array[$2]::uuid[]) s where s.client_id=$2 limit 1'
   into v_status,v_detail using p_empresa_id,p_client_id;
 exception when others then return null;
 end;
 if v_status is null then return null; end if;
 return jsonb_build_object('status',upper(v_status),'detail',coalesce(v_detail,'{}'::jsonb));
end; $$;
revoke all on function private.eva_clinic_lsx_client_status(uuid,uuid) from public,anon,authenticated,service_role;

-- Ativo na LSX? Só o mapa da frente Cortesia decide (contrato integrado, #807). Sem mapa ou sem
-- linha para o status: null (a projeção segura a mudança).
create function private.eva_clinic_lsx_status_active(p_status text)
returns boolean language plpgsql stable security definer set search_path='' as $$
declare v boolean;
begin
 if p_status is null or to_regclass('private.eva_client_status_lsx_map') is null then return null; end if;
 begin
  execute 'select m.lsx_active from private.eva_client_status_lsx_map m where m.status=$1' into v using p_status;
 exception when others then return null;
 end;
 return v;
end; $$;
revoke all on function private.eva_clinic_lsx_status_active(text) from public,anon,authenticated,service_role;

create function private.eva_clinic_lsx_status_projection(p_empresa_id uuid,p_product_id uuid,p_client_id uuid)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
 state jsonb:=private.eva_clinic_access_projection(p_empresa_id,p_product_id,p_client_id);
 fs text:=state->>'financialStatus'; st jsonb; hst jsonb; v_status text; v_holder text; v_active boolean;
 v_hold text; v_issue text;
begin
 if not private.eva_patient_plan_flag(p_empresa_id,'eva.lsx_status_autoapply') then return state; end if;
 -- Consulta grátis encerrada (20261007201959) é acesso clínico, não cobrança: segue como hoje.
 if state->>'clinicalAccessReason'='TRIAL_TERMINAL' then return state; end if;

 st:=private.eva_clinic_lsx_client_status(p_empresa_id,p_client_id);
 -- Sem estado que a reconciliação leve à LSX (ex.: degustação ou cortesia encerrada sem plano,
 -- status OPORTUNIDADE): só um status inativo no mapa gera efeito, e é inativar.
 if fs is null or fs not in ('PAGANTE','ATRASADO','CANCELADO') then
  if private.eva_clinic_lsx_status_active(st->>'status') is distinct from false then return state; end if;
  return state||jsonb_build_object('financialStatus','CANCELADO','providerPlanId',null,'coverageUntil',null,
   'clinicalAccessReason','CLIENT_STATUS_INACTIVE','clientStatus',st->>'status','heldFinancialStatus',fs,
   'version',encode(extensions.digest(coalesce(state->>'version','')||':status-inactive:'||(st->>'status'),'sha256'),'hex'));
 end if;

 v_status:=st->>'status';
 if v_status='DEPENDENTE' then
  v_holder:=st->'detail'->>'holder_client_id';
  if v_holder ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' and v_holder::uuid<>p_client_id then
   hst:=private.eva_clinic_lsx_client_status(p_empresa_id,v_holder::uuid);
   if hst->>'status' is not null and hst->>'status'<>'DEPENDENTE' then v_status:=hst->>'status'; end if;
  end if;
 end if;
 v_active:=private.eva_clinic_lsx_status_active(v_status);

 if v_active is null then v_hold:='STATUS_UNAVAILABLE'; v_issue:='lsx_status_unavailable';
 elsif v_active and fs='PAGANTE' then v_hold:=null;
 elsif not v_active and fs in ('ATRASADO','CANCELADO') then v_hold:=null;
 elsif v_active and v_status='INADIMPLENTE' then v_hold:='GRACE_PERIOD';
 elsif v_active then v_hold:='STATUS_ACTIVE_FINANCE_INACTIVE'; v_issue:='lsx_status_conflict';
 else v_hold:='PAYING_NEVER_INACTIVATED'; v_issue:='lsx_status_conflict';
 end if;

 -- Fecha os itens que não valem mais. A chave única inclui o status, então um RESOLVED antigo do
 -- mesmo código dá lugar ao novo (fica o mais recente).
 if exists(select 1 from public.eva_data_quality_issues i where i.empresa_id=p_empresa_id and i.entity_type='clinic.client_status'
  and i.entity_id=p_client_id and i.issue_code in ('lsx_status_unavailable','lsx_status_conflict')
  and i.issue_code is distinct from v_issue and i.status='OPEN') then
  delete from public.eva_data_quality_issues r where r.empresa_id=p_empresa_id and r.entity_type='clinic.client_status'
   and r.entity_id=p_client_id and r.status='RESOLVED' and r.issue_code in (select o.issue_code from public.eva_data_quality_issues o
    where o.empresa_id=p_empresa_id and o.entity_type='clinic.client_status' and o.entity_id=p_client_id and o.status='OPEN'
     and o.issue_code in ('lsx_status_unavailable','lsx_status_conflict') and o.issue_code is distinct from v_issue);
  update public.eva_data_quality_issues set status='RESOLVED',resolved_at=now()
   where empresa_id=p_empresa_id and entity_type='clinic.client_status' and entity_id=p_client_id
    and issue_code in ('lsx_status_unavailable','lsx_status_conflict') and issue_code is distinct from v_issue and status='OPEN';
 end if;
 if v_issue is not null then
  insert into public.eva_data_quality_issues(empresa_id,product_id,entity_type,entity_id,issue_code,severity,evidence)
  values(p_empresa_id,p_product_id,'clinic.client_status',p_client_id,v_issue,
   case when v_issue='lsx_status_conflict' then 'ERROR' else 'WARNING' end,
   jsonb_build_object('clientStatus',v_status,'financialStatus',fs,'hold',v_hold,'holderClientId',v_holder))
  on conflict(empresa_id,entity_type,entity_id,issue_code,status) do nothing;
 end if;

 if v_hold is null then return state; end if;
 return state||jsonb_build_object('financialStatus','HOLD','lsxHold',v_hold,'clientStatus',v_status,
  'heldFinancialStatus',fs,'version',encode(extensions.digest(coalesce(state->>'version','')||':hold:'||v_hold,'sha256'),'hex'));
end; $$;
revoke all on function private.eva_clinic_lsx_status_projection(uuid,uuid,uuid) from public,anon,authenticated,service_role;

-- A reconciliação passa a ler a projeção com status (patch do texto vivo, uma ocorrência exata).
do $$ declare body text; marker text; repl text;
begin
 select pg_get_functiondef('public.eva_clinic_financial_sync_claim_batch(uuid,uuid,integer)'::regprocedure) into body;
 marker:='private.eva_clinic_access_projection(b.empresa_id,b.product_id,b.client_id)';
 if (length(body)-length(replace(body,marker,'')))/length(marker)<>1 then raise exception 'lsx_status_claim_patch_mismatch'; end if;
 body:=replace(body,marker,'private.eva_clinic_lsx_status_projection(b.empresa_id,b.product_id,b.client_id)');
 -- Sem contrato, o claim aceita também a inativação pedida pelo status (CLIENT_STATUS_INACTIVE).
 marker:=$m$and state->>'billingMode' is distinct from 'COURTESY')$m$;
 repl:=$r$and state->>'billingMode' is distinct from 'COURTESY' and state->>'clinicalAccessReason' is distinct from 'CLIENT_STATUS_INACTIVE')$r$;
 if position(marker in body)=0 then
  -- 20261026210000 (degustação) already widened this guard to COURTESY and TRIAL.
  marker:=$m$and coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL'))$m$;
  repl:=$r$and coalesce(state->>'billingMode','') not in ('COURTESY','TRIAL') and state->>'clinicalAccessReason' is distinct from 'CLIENT_STATUS_INACTIVE')$r$;
 end if;
 if (length(body)-length(replace(body,marker,'')))/length(marker)<>1 then raise exception 'lsx_status_claim_contract_patch_mismatch'; end if;
 execute replace(body,marker,repl);
 select pg_get_functiondef('public.eva_clinic_financial_sync_complete(uuid,text,text,text,text,text)'::regprocedure) into body;
 marker:='private.eva_clinic_access_projection(q.empresa_id,q.product_id,q.client_id)';
 if (length(body)-length(replace(body,marker,'')))/length(marker)<>1 then raise exception 'lsx_status_complete_patch_mismatch'; end if;
 execute replace(body,marker,'private.eva_clinic_lsx_status_projection(q.empresa_id,q.product_id,q.client_id)');
end; $$;

-- status.changed (gravado só pela função única) acorda a reconciliação do cliente: a sync
-- UNKNOWN em espera de retry volta a valer já na próxima rodada (60 s). Nunca derruba o evento.
create function private.eva_clinic_lsx_status_changed()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 begin
  if new.aggregate_id is not null and private.eva_patient_plan_flag(new.empresa_id,'eva.lsx_status_autoapply') then
   update private.eva_clinic_financial_reconciliations set next_attempt_at=now(),updated_at=now()
    where empresa_id=new.empresa_id and client_id=new.aggregate_id and status='UNKNOWN' and next_attempt_at>now();
  end if;
 exception when others then null;
 end;
 return null;
end; $$;
revoke all on function private.eva_clinic_lsx_status_changed() from public,anon,authenticated,service_role;
create trigger trg_eva_clinic_lsx_status_changed
 after insert on public.eva_event_ledger
 for each row when (new.event_type='status.changed' and new.aggregate_type='client')
 execute function private.eva_clinic_lsx_status_changed();

-- Painel de saúde: LSX recusou e status em conflito viram itens críticos.
alter function private.eva_system_health_signals() rename to eva_system_health_signals_before_lsx_status;
revoke all on function private.eva_system_health_signals_before_lsx_status() from public,anon,authenticated,service_role;

create function private.eva_system_health_signals()
returns jsonb
language plpgsql
stable
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_signals jsonb := private.eva_system_health_signals_before_lsx_status();
  v_extra jsonb := '[]'::jsonb;
  v_refused bigint;
  v_conflict bigint;
  v_unavailable bigint;
begin
  select
    count(*) filter (where i.issue_code in ('lsx_suspension_forbidden','lsx_reactivation_forbidden')),
    count(*) filter (where i.issue_code = 'lsx_status_conflict'),
    count(*) filter (where i.issue_code = 'lsx_status_unavailable')
  into v_refused, v_conflict, v_unavailable
  from public.eva_data_quality_issues i
  where i.status = 'OPEN'
    and i.issue_code in ('lsx_suspension_forbidden','lsx_reactivation_forbidden','lsx_status_conflict','lsx_status_unavailable');

  if v_refused > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'lsx:refused',
      'label', 'A LSX recusou ativar ou inativar paciente (conferir permissão na LSX)',
      'detail', jsonb_build_object('open', v_refused));
  end if;
  if v_conflict > 0 then
    v_extra := v_extra || jsonb_build_object('key', 'lsx:status_conflict',
      'label', 'Status do cliente diverge do financeiro: a LSX não foi alterada',
      'detail', jsonb_build_object('open', v_conflict));
  end if;

  return v_signals
    || jsonb_build_object('critical', coalesce(v_signals->'critical','[]'::jsonb) || v_extra)
    || jsonb_build_object('lsxStatus', jsonb_build_object(
      'refused', v_refused, 'conflict', v_conflict, 'statusUnavailable', v_unavailable));
end;
$$;
revoke all on function private.eva_system_health_signals() from public,anon,authenticated,service_role;

notify pgrst,'reload schema';
commit;
