-- eva_pricing_single_source_20261031 (frente F4 do Trem 47): o produto MobiMedical é a fonte única de
-- preço, editável pelo C-level com auditoria. Decisão do dono (29/10): valores do banco
-- (especialista R$ 149,90 / assinante R$ 99,90; psicologia e nutrição R$ 75,00 / assinante R$ 49,90),
-- editáveis e refletindo no sistema inteiro.
--
-- 1. public.eva_pricing_mobimedical(empresa): o que o sistema vende, num lugar só, para a tela, a Eva
--    e o simulador: planos ativos (eva_finance_offers do eva_mobimedical_plan_control), consulta
--    avulsa por regra (private.eva_consultation_price_rules, pagante e não pagante) e contratos
--    especiais (tabela nova). Só leitura; membro com acesso à empresa no CRM.
-- 2. public.eva_pricing_consultation_save: a Diretoria (C-level) muda o valor de uma regra da
--    consulta. O mesmo comando repassa o valor aos agentes (agent_clinic_config.pricing_rules) e às
--    ofertas da consulta do catálogo da clínica pelas funções da 20261028270000 (que pausam a oferta
--    alterada até nova liberação, como já era a regra). A tabela é única da plataforma: só o
--    C-level titular muda; eva_pricing_consultation_impact devolve antes (sem gravar) a lista de
--    empresas afetadas para a tela avisar, e o salvar grava auditoria + evento pricing.consultation.changed
--    em cada empresa afetada. O portão da consulta paga já lê a tabela única.
-- 3. public.eva_pricing_special_contracts + eva_pricing_special_contract_save: contratos especiais
--    (prefeitura, licitação, empresa) com preço por vida e tabela própria de consulta. Só cadastro:
--    nada cobra por eles ainda (a venda continua pelas ofertas aprovadas).
-- 4. Ofertas fora do MVP ou repetidas no catálogo da clínica (gestor_clinica_catalog): esta migration
--    NÃO pausa nada. A Diretoria vê a lista (eva_finance_offers_pause_candidates: NR-1 e as que repetem
--    pelo nome um plano do eva_mobimedical_plan_control, com venda ligada e contratos vivos) e, com a
--    flag eva.finance_offers_cleanup ligada, pausa as que o dono aprovar (eva_finance_offers_pause):
--    active=false com comando + evento + auditoria. Nada é apagado; voltar a vender =
--    public.eva_finance_mobimedical_offer_activate (com aprovação), como qualquer oferta.
-- Plano: editar = RPCs que já existem (eva_finance_mobimedical_offer_upsert/activate, com aprovação).
-- Sem efeito externo: não cobra, não chama gateway nem LSX.
--
-- SECURITY DEFINER (justificativa): as regras de preço, a auditoria e os contratos especiais ficam
-- em tabelas sem leitura direta; a leitura exige acesso à empresa no CRM e a gravação exige a
-- Diretoria (private.eva_diretoria_actor_assert: perfil ativo, membro com org.manage e C-level).
-- Área sensível (financeiro): revisão humana.

begin;

-- ── 1. Auditoria e contratos especiais ───────────────────────────────────────────────────────
create table if not exists private.eva_pricing_audit (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  kind text not null check (kind in ('consultation_rule','special_contract','offer_pause')),
  ref text not null,
  before jsonb,
  after jsonb,
  reason text not null check (char_length(btrim(reason)) between 3 and 1000),
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table private.eva_pricing_audit enable row level security;
drop policy if exists eva_pricing_audit_no_direct_access on private.eva_pricing_audit;
create policy eva_pricing_audit_no_direct_access on private.eva_pricing_audit
  for all to public using (false) with check (false);
revoke all on private.eva_pricing_audit from public,anon,authenticated,service_role;

create table if not exists public.eva_pricing_special_contracts (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  name text not null check (char_length(btrim(name)) between 3 and 160),
  price_per_life_cents bigint check (price_per_life_cents>0),
  consultation_prices jsonb not null default '{}'::jsonb check (jsonb_typeof(consultation_prices)='object'),
  active boolean not null default true,
  notes text check (char_length(notes)<=1000),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  unique (empresa_id, name)
);
alter table public.eva_pricing_special_contracts enable row level security;
revoke all on public.eva_pricing_special_contracts from public,anon,authenticated;
drop policy if exists eva_pricing_special_contracts_rpc_only on public.eva_pricing_special_contracts;
create policy eva_pricing_special_contracts_rpc_only on public.eva_pricing_special_contracts
  for all to authenticated using (false) with check (false);
drop policy if exists eva_patient_auth_lock on public.eva_pricing_special_contracts;
create policy eva_patient_auth_lock on public.eva_pricing_special_contracts as restrictive for all to authenticated
  using ((select public.eva_patient_auth_session_gate()))
  with check ((select public.eva_patient_auth_session_gate()));

-- ── 2. Leitura: fonte única ──────────────────────────────────────────────────────────────────
create or replace function public.eva_pricing_mobimedical(p_empresa_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
begin
  if p_empresa_id is null or auth.uid() is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  return jsonb_build_object(
    'planos',coalesce((select jsonb_agg(jsonb_build_object('offer_id',o.id,'name',o.name,'amount_cents',o.amount_cents,
        'billing_interval',o.billing_interval) order by o.amount_cents, o.name)
      from public.eva_finance_offers o
     where o.empresa_id=p_empresa_id and o.active and o.legacy_source='eva_mobimedical_plan_control'),'[]'::jsonb),
    'consultas',coalesce((select jsonb_agg(jsonb_build_object('rule_code',r.rule_code,'label',r.label,
        'nao_assinante_cents',r.non_subscriber_cents,'assinante_cents',r.subscriber_cents,
        'padrao',r.name_pattern is null,'updated_at',r.updated_at) order by r.name_pattern nulls last)
      from private.eva_consultation_price_rules r),'[]'::jsonb),
    'contratos_especiais',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,
        'price_per_life_cents',c.price_per_life_cents,'consultation_prices',c.consultation_prices,
        'active',c.active,'updated_at',c.updated_at) order by c.name)
      from public.eva_pricing_special_contracts c where c.empresa_id=p_empresa_id),'[]'::jsonb),
    'regra','Assinante = PAGANTE ou DEPENDENTE de plano próprio; cortesia e degustação pagam cheio.');
end; $$;
revoke all on function public.eva_pricing_mobimedical(uuid) from public,anon,service_role;
grant execute on function public.eva_pricing_mobimedical(uuid) to authenticated;

-- ── 3. Edição da consulta (C-level titular) ──────────────────────────────────────────────────
-- Empresas afetadas pela tabela única JÁ com o valor novo: agentes cujo pricing_rules muda e
-- ofertas da consulta do catálogo da clínica que a 20261028270000 pausaria.
create or replace function private.eva_pricing_consultation_affected()
returns jsonb language sql stable security definer set search_path='' as $$
  with ag as (
    select a.empresa_id, count(*) n from public.agent_clinic_config c join public.agents a on a.id=c.agent_id
     where jsonb_typeof(c.pricing_rules)='array'
       and c.pricing_rules is distinct from private.eva_preco_unico_pricing_rules(c.pricing_rules)
       and a.empresa_id is not null
     group by a.empresa_id
  ), ofe as (
    select f.empresa_id, count(*) n from public.eva_finance_offers f
      join private.eva_consultation_price_rules r
        on r.rule_code=case when f.legacy_id='consulta_medica' then 'ESPECIALISTA' else 'PSICOLOGIA_NUTRICAO' end
     where f.legacy_source='gestor_clinica_catalog' and f.legacy_id in ('consulta_medica','psicologo','nutricionista')
       and (f.amount_cents<>r.non_subscriber_cents or f.billing_interval<>'one_time')
     group by f.empresa_id
  )
  select coalesce(jsonb_agg(jsonb_build_object('empresa_id',e.id,'name',e.name,
      'agentes',coalesce(ag.n,0),'ofertas_pausadas',coalesce(ofe.n,0)) order by e.name),'[]'::jsonb)
    from public.crm_empresas e
    left join ag on ag.empresa_id=e.id
    left join ofe on ofe.empresa_id=e.id
   where ag.n is not null or ofe.n is not null
$$;
revoke all on function private.eva_pricing_consultation_affected() from public,anon,authenticated,service_role;

create or replace function private.eva_pricing_consultation_assert(p_empresa_id uuid, p_rule_code text,
  p_non_subscriber_cents bigint, p_subscriber_cents bigint)
returns uuid language plpgsql stable security definer set search_path='' as $$
declare v_actor uuid;
begin
  v_actor:=private.eva_diretoria_actor_assert(p_empresa_id);
  -- A tabela da consulta é única da plataforma (vale para os agentes e ofertas de todas as
  -- empresas): só o dono único (C-level titular) muda.
  if not coalesce(private.eva_is_active_single_owner(v_actor),false) then
    raise exception 'Só o C-level titular muda o preço da consulta.' using errcode='42501', hint='preco_so_dono';
  end if;
  if p_non_subscriber_cents is null or p_subscriber_cents is null or p_subscriber_cents<=0
     or p_subscriber_cents>p_non_subscriber_cents or p_non_subscriber_cents>10000000 then
    raise exception 'Valor inválido: o preço do assinante tem de ser maior que zero e até o preço cheio.'
      using errcode='22023', hint='preco_invalido';
  end if;
  if not exists(select 1 from private.eva_consultation_price_rules where rule_code=upper(btrim(coalesce(p_rule_code,'')))) then
    raise exception 'Regra de preço não encontrada.' using errcode='22023', hint='preco_regra';
  end if;
  return v_actor;
end; $$;
revoke all on function private.eva_pricing_consultation_assert(uuid,text,bigint,bigint) from public,anon,authenticated,service_role;

-- Prévia para a tela avisar ANTES de salvar: quais empresas mudam (agentes e ofertas pausadas).
-- Não grava nada: o valor novo é aplicado num bloco que é desfeito no fim.
create or replace function public.eva_pricing_consultation_impact(p_empresa_id uuid, p_rule_code text,
  p_non_subscriber_cents bigint, p_subscriber_cents bigint)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_list jsonb;
begin
  perform private.eva_pricing_consultation_assert(p_empresa_id,p_rule_code,p_non_subscriber_cents,p_subscriber_cents);
  begin
    update private.eva_consultation_price_rules set non_subscriber_cents=p_non_subscriber_cents,
      subscriber_cents=p_subscriber_cents where rule_code=upper(btrim(p_rule_code));
    v_list:=private.eva_pricing_consultation_affected();
    raise exception 'previa' using errcode='P0001';
  exception when sqlstate 'P0001' then null;
  end;
  return jsonb_build_object('ruleCode',upper(btrim(p_rule_code)),'empresasAfetadas',coalesce(v_list,'[]'::jsonb),
    'aviso','O preço da consulta é único da plataforma: muda os agentes e pausa as ofertas de consulta destas empresas até nova liberação.');
end; $$;
revoke all on function public.eva_pricing_consultation_impact(uuid,text,bigint,bigint) from public,anon,service_role;
grant execute on function public.eva_pricing_consultation_impact(uuid,text,bigint,bigint) to authenticated;

create or replace function public.eva_pricing_consultation_save(p_empresa_id uuid, p_rule_code text,
  p_non_subscriber_cents bigint, p_subscriber_cents bigint, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; r private.eva_consultation_price_rules; v_offers integer; v_agents integer; v_list jsonb;
  v_before jsonb; v_after jsonb; v_emp uuid;
begin
  v_actor:=private.eva_pricing_consultation_assert(p_empresa_id,p_rule_code,p_non_subscriber_cents,p_subscriber_cents);
  if nullif(btrim(coalesce(p_reason,'')),'') is null or char_length(p_reason)>1000 then
    raise exception 'Escreva o motivo da mudança de preço.' using errcode='22023', hint='preco_motivo';
  end if;
  select * into r from private.eva_consultation_price_rules where rule_code=upper(btrim(p_rule_code)) for update;
  if r.non_subscriber_cents=p_non_subscriber_cents and r.subscriber_cents=p_subscriber_cents then
    return jsonb_build_object('ruleCode',r.rule_code,'changed',false,'empresasAfetadas','[]'::jsonb);
  end if;
  update private.eva_consultation_price_rules set non_subscriber_cents=p_non_subscriber_cents,
    subscriber_cents=p_subscriber_cents, updated_at=pg_catalog.now() where rule_code=r.rule_code;
  v_list:=private.eva_pricing_consultation_affected();
  -- Reflete nos agentes e nas ofertas da consulta (mesmas funções da 20261028270000).
  update public.agent_clinic_config set pricing_rules=private.eva_preco_unico_pricing_rules(pricing_rules)
   where jsonb_typeof(pricing_rules)='array'
     and pricing_rules is distinct from private.eva_preco_unico_pricing_rules(pricing_rules);
  get diagnostics v_agents=row_count;
  v_offers:=private.eva_preco_unico_ofertas(null);
  v_before:=jsonb_build_object('non_subscriber_cents',r.non_subscriber_cents,'subscriber_cents',r.subscriber_cents);
  v_after:=jsonb_build_object('non_subscriber_cents',p_non_subscriber_cents,'subscriber_cents',p_subscriber_cents,
    'empresas_afetadas',v_list);
  -- Auditoria e evento na empresa de quem mudou e em cada empresa afetada.
  for v_emp in select p_empresa_id union select (x->>'empresa_id')::uuid from jsonb_array_elements(v_list) x loop
    insert into private.eva_pricing_audit(empresa_id,kind,ref,before,after,reason,actor_user_id)
    values(v_emp,'consultation_rule',r.rule_code,v_before,v_after,btrim(p_reason),v_actor);
    insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
    values(v_emp,'pricing',null,'pricing.consultation.changed',
      jsonb_build_object('ruleCode',r.rule_code,'changedFromEmpresa',p_empresa_id,
        'before',jsonb_build_object('nonSubscriberCents',r.non_subscriber_cents,'subscriberCents',r.subscriber_cents),
        'after',jsonb_build_object('nonSubscriberCents',p_non_subscriber_cents,'subscriberCents',p_subscriber_cents),
        'agentsUpdated',v_agents,'offersPaused',v_offers,'empresasAfetadas',jsonb_array_length(v_list),
        'externalEffects',false),v_actor);
  end loop;
  return jsonb_build_object('ruleCode',r.rule_code,'changed',true,'agentsUpdated',v_agents,'offersPaused',v_offers,
    'empresasAfetadas',v_list,'externalEffects',false);
end; $$;
revoke all on function public.eva_pricing_consultation_save(uuid,text,bigint,bigint,text) from public,anon,service_role;
grant execute on function public.eva_pricing_consultation_save(uuid,text,bigint,bigint,text) to authenticated;

-- ── 4. Contratos especiais (C-level) ─────────────────────────────────────────────────────────
create or replace function public.eva_pricing_special_contract_save(p_empresa_id uuid, p_id uuid, p_name text,
  p_price_per_life_cents bigint, p_consultation_prices jsonb, p_active boolean, p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; c public.eva_pricing_special_contracts; v_before jsonb; k text;
begin
  v_actor:=private.eva_diretoria_actor_assert(p_empresa_id);
  if nullif(btrim(coalesce(p_reason,'')),'') is null or char_length(p_reason)>1000 then
    raise exception 'Escreva o motivo.' using errcode='22023', hint='preco_motivo';
  end if;
  if char_length(btrim(coalesce(p_name,''))) not between 3 and 160 then
    raise exception 'Nome do contrato inválido.' using errcode='22023', hint='preco_nome';
  end if;
  if p_price_per_life_cents is not null and (p_price_per_life_cents<=0 or p_price_per_life_cents>10000000) then
    raise exception 'Preço por vida inválido.' using errcode='22023', hint='preco_invalido';
  end if;
  if p_consultation_prices is not null then
    if jsonb_typeof(p_consultation_prices)<>'object' then
      raise exception 'Tabela de consultas inválida.' using errcode='22023', hint='preco_tabela';
    end if;
    for k in select jsonb_object_keys(p_consultation_prices) loop
      if not exists(select 1 from private.eva_consultation_price_rules r where r.rule_code=k)
         or jsonb_typeof(p_consultation_prices->k)<>'object'
         or coalesce((p_consultation_prices->k->>'non_subscriber_cents')::bigint,0)<=0
         or coalesce((p_consultation_prices->k->>'subscriber_cents')::bigint,0)<=0
         or (p_consultation_prices->k->>'subscriber_cents')::bigint>(p_consultation_prices->k->>'non_subscriber_cents')::bigint then
        raise exception 'Tabela de consultas inválida em %.', k using errcode='22023', hint='preco_tabela';
      end if;
    end loop;
  end if;
  if p_id is not null then
    select * into c from public.eva_pricing_special_contracts where id=p_id and empresa_id=p_empresa_id for update;
    if c.id is null then raise exception 'Contrato especial não encontrado.' using errcode='22023'; end if;
    v_before:=to_jsonb(c)-'created_by'-'updated_by';
    update public.eva_pricing_special_contracts set name=btrim(p_name), price_per_life_cents=p_price_per_life_cents,
      consultation_prices=coalesce(p_consultation_prices,'{}'::jsonb), active=coalesce(p_active,true),
      updated_by=v_actor, updated_at=pg_catalog.now() where id=c.id returning * into c;
  else
    insert into public.eva_pricing_special_contracts(empresa_id,name,price_per_life_cents,consultation_prices,active,created_by,updated_by)
    values(p_empresa_id,btrim(p_name),p_price_per_life_cents,coalesce(p_consultation_prices,'{}'::jsonb),coalesce(p_active,true),v_actor,v_actor)
    returning * into c;
  end if;
  insert into private.eva_pricing_audit(empresa_id,kind,ref,before,after,reason,actor_user_id)
  values(p_empresa_id,'special_contract',c.id::text,v_before,to_jsonb(c)-'created_by'-'updated_by',btrim(p_reason),v_actor);
  insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,payload,actor_user_id)
  values(p_empresa_id,'pricing',c.id,'pricing.special_contract.changed',
    jsonb_build_object('contractId',c.id,'created',v_before is null,'active',c.active,'externalEffects',false),v_actor);
  return jsonb_build_object('id',c.id,'created',v_before is null,'active',c.active);
end; $$;
revoke all on function public.eva_pricing_special_contract_save(uuid,uuid,text,bigint,jsonb,boolean,text) from public,anon,service_role;
grant execute on function public.eva_pricing_special_contract_save(uuid,uuid,text,bigint,jsonb,boolean,text) to authenticated;

-- ── 5. Ofertas NR-1 e repetidas: lista para o dono aprovar + pausa atrás de flag ─────────────
-- dono: Diretoria da MobiMedical liga eva.finance_offers_cleanup só depois de aprovar a lista de
-- eva_finance_offers_pause_candidates no teste. Desligada, nada é pausado.
insert into private.eva_feature_flag_defaults (flag_key, enabled)
values ('eva.finance_offers_cleanup', false)
on conflict (flag_key) do nothing;

create or replace function private.eva_pricing_offer_norm(p_name text)
returns text language sql immutable set search_path='' as $$
  select pg_catalog.regexp_replace(pg_catalog.lower(pg_catalog.translate(coalesce(p_name,''),
    'ÁÀÂÃÄáàâãäÉÈÊËéèêëÍÌÎÏíìîïÓÒÔÕÖóòôõöÚÙÛÜúùûüÇç','AAAAAaaaaaEEEEeeeeIIIIiiiiOOOOOoooooUUUUuuuuCc')),
    '(^|\s)(p\.?\s?a\.?|plano|pronto atendimento)(\s|$)|[^a-z0-9]+','','g')
$$;
revoke all on function private.eva_pricing_offer_norm(text) from public,anon,authenticated,service_role;

-- Candidatas: ativas do catálogo da clínica, fora a consulta, que são NR-1 ou repetem pelo nome um
-- plano do produto MobiMedical. Traz o que o dono precisa para decidir (venda ligada, contratos vivos).
create or replace function private.eva_finance_offer_pause_candidates(p_empresa uuid)
returns table(offer_id uuid, name text, amount_cents bigint, billing_interval text, sale_product_id uuid,
  active_contracts bigint, reason text)
language sql stable security definer set search_path='' as $$
  select f.id, f.name, f.amount_cents, f.billing_interval, f.sale_product_id,
    (select count(*) from public.eva_finance_contracts c where c.offer_id=f.id and c.status in ('draft','active','suspended')),
    case when f.name ~* 'nr[ -]?1' then 'NR-1 fica fora do MVP (decisão do dono 29/10)'
      else 'Repete um plano do produto MobiMedical (fonte única)' end
    from public.eva_finance_offers f
   where f.empresa_id=p_empresa and f.legacy_source='gestor_clinica_catalog' and f.active
     and coalesce(f.legacy_id,'') not in ('consulta_medica','psicologo','nutricionista')
     and (f.name ~* 'nr[ -]?1'
       or (private.eva_pricing_offer_norm(f.name)<>'' and exists(select 1 from public.eva_finance_offers p
         where p.empresa_id=f.empresa_id and p.id<>f.id and p.legacy_source='eva_mobimedical_plan_control'
           and private.eva_pricing_offer_norm(p.name)=private.eva_pricing_offer_norm(f.name))))
$$;
revoke all on function private.eva_finance_offer_pause_candidates(uuid) from public,anon,authenticated,service_role;

create or replace function public.eva_finance_offers_pause_candidates(p_empresa_id uuid)
returns setof jsonb language plpgsql stable security definer set search_path='' as $$
begin
  perform private.eva_diretoria_actor_assert(p_empresa_id);
  return query select jsonb_build_object('offer_id',c.offer_id,'name',c.name,'amount_cents',c.amount_cents,
      'billing_interval',c.billing_interval,'sale_product_id',c.sale_product_id,'active_contracts',c.active_contracts,
      'reason',c.reason)
    from private.eva_finance_offer_pause_candidates(p_empresa_id) c order by c.name;
end; $$;
revoke all on function public.eva_finance_offers_pause_candidates(uuid) from public,anon,service_role;
grant execute on function public.eva_finance_offers_pause_candidates(uuid) to authenticated;

-- Pausa (active=false) só as ofertas aprovadas pelo dono que ainda são candidatas. Nada é apagado;
-- voltar a vender = public.eva_finance_mobimedical_offer_activate (com aprovação).
create or replace function public.eva_finance_offers_pause(p_empresa_id uuid, p_offer_ids uuid[], p_reason text)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare v_actor uuid; c record; v_cmd uuid; v_payload jsonb; v_paused jsonb:='[]'::jsonb;
begin
  v_actor:=private.eva_diretoria_actor_assert(p_empresa_id);
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.finance_offers_cleanup') then
    raise exception 'A limpeza de ofertas ainda não está ligada nesta empresa.' using errcode='0A000', hint='ofertas_limpeza_desligada';
  end if;
  if nullif(btrim(coalesce(p_reason,'')),'') is null or char_length(p_reason)>1000 then
    raise exception 'Escreva o motivo.' using errcode='22023', hint='preco_motivo';
  end if;
  if p_offer_ids is null or pg_catalog.cardinality(p_offer_ids) not between 1 and 100 then
    raise exception 'Escolha de 1 a 100 ofertas.' using errcode='22023', hint='ofertas_lista';
  end if;
  for c in select x.* from private.eva_finance_offer_pause_candidates(p_empresa_id) x
      where x.offer_id=any(p_offer_ids) order by x.offer_id loop
    perform 1 from public.eva_finance_offers f where f.id=c.offer_id and f.active for update;
    if not found then continue; end if;
    v_cmd:=gen_random_uuid();
    v_payload:=jsonb_build_object('offerId',c.offer_id,'name',c.name,
      'before',jsonb_build_object('active',true,'amountCents',c.amount_cents,'billingInterval',c.billing_interval,
        'saleProductId',c.sale_product_id,'activeContracts',c.active_contracts),
      'after',jsonb_build_object('active',false),'reason',c.reason,'ownerReason',btrim(p_reason),'actorId',v_actor);
    insert into public.eva_commands(id,empresa_id,command_type,aggregate_type,aggregate_id,idempotency_key,payload,status,
      required_capability,risk_class,external_effect,dry_run,reason_code,result,actor_user_id,approved_by,approved_at)
    values(v_cmd,p_empresa_id,'finance.mobimedical.offer.pause','finance.offer',c.offer_id,
      'f47-4-pausa:'||c.offer_id::text||':'||v_cmd::text,v_payload,'EXECUTED','finance.management.manage','HIGH',false,false,
      'FINANCE_CONTROL',jsonb_build_object('offerId',c.offer_id,'active',false,'externalEffects',false,'commandId',v_cmd),
      v_actor,v_actor,pg_catalog.now());
    update public.eva_finance_offers set active=false, updated_at=pg_catalog.now() where id=c.offer_id;
    insert into public.eva_event_ledger(empresa_id,aggregate_type,aggregate_id,event_type,reason_code,payload,causation_id,actor_user_id)
    values(p_empresa_id,'finance.offer',c.offer_id,'finance.mobimedical.offer.paused','FINANCE_CONTROL',v_payload,v_cmd,v_actor);
    insert into private.eva_pricing_audit(empresa_id,kind,ref,before,after,reason,actor_user_id)
    values(p_empresa_id,'offer_pause',c.offer_id::text,v_payload->'before',v_payload->'after',btrim(p_reason),v_actor);
    v_paused:=v_paused||jsonb_build_array(jsonb_build_object('offer_id',c.offer_id,'name',c.name));
  end loop;
  return jsonb_build_object('paused',v_paused,'count',jsonb_array_length(v_paused),'externalEffects',false);
end; $$;
revoke all on function public.eva_finance_offers_pause(uuid,uuid[],text) from public,anon,service_role;
grant execute on function public.eva_finance_offers_pause(uuid,uuid[],text) to authenticated;

commit;
