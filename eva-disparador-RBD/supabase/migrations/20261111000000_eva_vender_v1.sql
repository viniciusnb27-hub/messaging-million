-- eva_vender_v1_20261111 (Trem V1 "Eva Vende", frente E1): banco do modo vendedor.
--
-- O que é novo (tudo aditivo, atrás da flag eva.vender_v1, desligada):
--   1. Flag eva.vender_v1 (desligada).
--   2. public.eva_vender_v1_enabled: lê a flag por empresa para as RPCs INVOKER (o vendedor não tem
--      USAGE no schema private).
--   3. public.eva_vendedor_venda_checar_produto + public.eva_vendedor_venda_criar (7 argumentos):
--      criam o lead no funil do produto (pipelines.product_key, etapa EM_CONTATO). A criar de 5
--      argumentos e a checar de 4 argumentos NÃO mudam: o front atual segue igual. Não existe
--      crm_leads.product_code: o produto do lead é o product_key do funil dele.
--   4. public.eva_product_plans_list: planos aprovados dos produtos com venda ligada.
--   5. public.eva_seller_postsale_queue: fila de pós-venda SÓ do vendedor autenticado.
--
-- Não toca provedor, WhatsApp, fila, financeiro (só leitura), segredo nem Edge Function.
-- Nenhuma tabela nova. Datas de "hoje" em America/Sao_Paulo.
begin;

-- dono: Ederson (liga eva.vender_v1 por empresa depois de validar o modo vendedor com a Juliana).
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.vender_v1', false,
  jsonb_build_object('description', 'Modo vendedor da Eva (Hoje, cockpit, proposta multi-produto, pós-venda).',
    'release', 'eva_vender_v1_20261111'))
on conflict (flag_key) do nothing;

-- SECURITY DEFINER (justificativa): a flag mora em private.*, onde o vendedor não tem USAGE. Só
-- devolve um booleano da PRÓPRIA empresa de quem chama; confere login e vínculo com a empresa;
-- search_path vazio; não escreve nada; EXECUTE só para authenticated.
create or replace function public.eva_vender_v1_enabled(p_empresa_id uuid)
returns boolean language plpgsql stable security definer set search_path='' as $$
begin
  if auth.uid() is null or p_empresa_id is null
     or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  return private.eva_patient_plan_flag(p_empresa_id,'eva.vender_v1');
end; $$;
revoke all on function public.eva_vender_v1_enabled(uuid) from public,anon,service_role;
grant execute on function public.eva_vender_v1_enabled(uuid) to authenticated;

-- ── Nova venda por produto ──────────────────────────────────────────────────────────────────
-- Mesma checagem de public.eva_vendedor_venda_checar (bloqueio, duplicado sem revelar o dono),
-- mas o funil vem do produto. MOBIMEDICAL sem funil marcado com product_key cai na busca antiga
-- (funil com EM_CONTATO + DEGUSTACAO_REALIZADA), para o comportamento de hoje não mudar.
-- SECURITY DEFINER (justificativa): igual à checar original; enxerga leads, documentos e supressões
-- que a RLS de quem pergunta esconde. Só devolve estado, o id do PRÓPRIO lead e ids de funil;
-- search_path vazio; confere empresa e flag no corpo; não escreve; EXECUTE só para authenticated.
create or replace function public.eva_vendedor_venda_checar_produto(
  p_empresa_id uuid, p_telefone text, p_cpf text default null, p_cnpj text default null,
  p_product_code text default 'MOBIMEDICAL')
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_product text:=upper(btrim(coalesce(nullif(btrim(p_product_code),''),'MOBIMEDICAL')));
  v_phone text; v_digits text; v_variants text[]; v_hash text; v_hash_opt text;
  v_cpf text:=nullif(regexp_replace(coalesce(p_cpf,''),'[^0-9]','','g'),'');
  v_cnpj text:=nullif(btrim(coalesce(p_cnpj,'')),'');
  v_match jsonb; v_lead uuid; v_owner uuid; v_pipeline uuid; v_stage uuid; v_written boolean;
begin
  if v_uid is null or p_empresa_id is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.vendedor_nova_venda') then
    raise exception 'Nova venda ainda não está ligada nesta empresa.' using errcode='0A000', hint='vendedor_nova_venda_desligado';
  end if;
  if v_product<>'MOBIMEDICAL' and not private.eva_patient_plan_flag(p_empresa_id,'eva.vender_v1') then
    raise exception 'Venda de outros produtos ainda não está ligada nesta empresa.' using errcode='0A000', hint='vender_v1_desligado';
  end if;
  if v_product !~ '^[A-Z0-9_]{2,40}$' then
    raise exception 'Produto inválido.' using errcode='22023', hint='produto_invalido';
  end if;
  v_phone:=private.eva_phone_br_canonical(p_telefone);
  if v_phone is null then
    return jsonb_build_object('status','telefone_invalido');
  end if;
  v_digits:=v_phone;
  v_variants:=private.eva_whatsapp_destination_variants(v_digits);
  v_hash:=private.eva_whatsapp_destination_hash(v_digits);
  v_hash_opt:=encode(extensions.digest(private.eva_br_mobile_ninth_digit(v_digits),'sha256'),'hex');

  if exists (select 1 from public.crm_contact_suppressions s
      where s.empresa_id=p_empresa_id and s.active and s.channel in ('all','whatsapp')
        and (s.destination_hash in (v_hash,v_hash_opt)
          or s.lead_id in (select i.lead_id from public.crm_lead_identities i
              where i.empresa_id=p_empresa_id and i.kind in ('phone','phone_br')
                and i.canonical_value=any(coalesce(v_variants,array[]::text[])||array[v_phone]))))
     or exists (select 1 from public.crm_contact_preferences pr
       join public.crm_lead_identities i on i.lead_id=pr.lead_id and i.empresa_id=pr.empresa_id
       where pr.empresa_id=p_empresa_id and pr.channel='whatsapp' and pr.preference='opted_out'
         and i.kind in ('phone','phone_br') and i.canonical_value=any(coalesce(v_variants,array[]::text[])||array[v_phone]))
     or exists (select 1 from public.blacklist b
       where b.phone=any(coalesce(v_variants,array[]::text[])||array[v_phone])
         and (b.user_id in (select m.user_id from public.crm_empresa_members m where m.empresa_id=p_empresa_id)
           or b.device_id in (select a.device_id from public.device_empresa_assignments a
               where a.empresa_id=p_empresa_id and a.released_at is null))) then
    return jsonb_build_object('status','bloqueado');
  end if;

  v_match:=private.eva_customer_identity_resolve(p_empresa_id,v_phone,v_cpf,v_cnpj);
  v_lead:=nullif(v_match->>'leadId','')::uuid;
  if v_lead is not null then
    select l.assigned_seller_id into v_owner from public.crm_leads l
      where l.id=v_lead and l.empresa_id=p_empresa_id;
    if v_owner is not distinct from v_uid then
      return jsonb_build_object('status','meu','leadId',v_lead);
    end if;
    return jsonb_build_object('status','outro');
  end if;

  -- Funil do produto: pipelines.product_key = produto, etapa EM_CONTATO pela chave (nunca pelo nome).
  select s.pipeline_id, s.id into v_pipeline, v_stage
    from public.pipeline_stages s
    join public.pipelines p on p.id=s.pipeline_id and p.empresa_id=p_empresa_id and p.archived_at is null
   where s.funnel_key='EM_CONTATO' and s.archived_at is null
     and p.product_key=v_product
     and private.can_access_pipeline(v_uid,p.id)
   order by p.created_at, p.id limit 1;
  if v_stage is null and v_product='MOBIMEDICAL' then
    select s.pipeline_id, s.id into v_pipeline, v_stage
      from public.pipeline_stages s
      join public.pipelines p on p.id=s.pipeline_id and p.empresa_id=p_empresa_id and p.archived_at is null
     where s.funnel_key='EM_CONTATO' and s.archived_at is null
       and exists (select 1 from public.pipeline_stages d where d.pipeline_id=p.id and d.funnel_key='DEGUSTACAO_REALIZADA')
       and private.can_access_pipeline(v_uid,p.id)
     order by p.created_at, p.id limit 1;
  end if;
  if v_stage is null then
    return jsonb_build_object('status','sem_funil','productCode',v_product);
  end if;

  v_written:=coalesce(private.eva_whatsapp_destination_validated_internal(p_empresa_id,v_phone),false);
  return jsonb_build_object('status','livre','telefone',v_phone,'pipelineId',v_pipeline,'stageId',v_stage,
    'whatsappValidado',v_written);
end; $$;
revoke all on function public.eva_vendedor_venda_checar_produto(uuid,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_checar_produto(uuid,text,text,text,text) to authenticated;

-- Criar por produto. SECURITY INVOKER: o insert passa pela RLS de quem chama ("Sellers insert own
-- CRM leads"). p_product_code é obrigatório de propósito: com default, a chamada de 5 argumentos
-- ficaria ambígua com a função antiga (que continua igual) e o Postgres recusaria. p_origem = 'pap'
-- grava routing_source = 'field_sale' (venda de campo); null/vazio não grava nada.
create or replace function public.eva_vendedor_venda_criar(
  p_empresa_id uuid, p_nome text, p_telefone text, p_documento text, p_observacao text,
  p_product_code text, p_origem text default null)
returns jsonb language plpgsql volatile security invoker set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_nome text:=btrim(coalesce(p_nome,''));
  v_doc text:=regexp_replace(upper(coalesce(p_documento,'')),'[^0-9A-Z]','','g');
  v_product text:=upper(btrim(coalesce(nullif(btrim(p_product_code),''),'MOBIMEDICAL')));
  v_origem text:=lower(btrim(coalesce(p_origem,'')));
  v_cpf text; v_cnpj text; v_chk jsonb; v_lead uuid;
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para criar uma venda.' using errcode='42501';
  end if;
  if char_length(v_nome) not between 2 and 200 then
    raise exception 'Informe o nome do cliente.' using errcode='22023', hint='nome_invalido';
  end if;
  if v_doc<>'' and char_length(v_doc) not in (11,14) then
    raise exception 'CPF ou CNPJ inválido.' using errcode='22023', hint='documento_invalido';
  end if;
  if v_origem not in ('','pap') then
    raise exception 'Origem da venda inválida.' using errcode='22023', hint='origem_invalida';
  end if;
  v_cpf:=case when char_length(v_doc)=11 then v_doc end;
  v_cnpj:=case when char_length(v_doc)=14 then v_doc end;
  v_chk:=public.eva_vendedor_venda_checar_produto(p_empresa_id,p_telefone,v_cpf,v_cnpj,v_product);
  if v_chk->>'status'='sem_funil' then
    raise exception 'Este produto ainda não tem funil de vendas nesta empresa.'
      using errcode='22023', hint='produto_sem_funil';
  end if;
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  perform pg_advisory_xact_lock(hashtextextended(
    'eva_vendedor_venda:'||p_empresa_id::text||':'||(v_chk->>'telefone'),0));
  if coalesce(v_cpf,v_cnpj) is not null then
    perform pg_advisory_xact_lock(hashtextextended(
      'eva_vendedor_venda_doc:'||p_empresa_id::text||':'||coalesce(v_cpf,v_cnpj),0));
  end if;
  v_chk:=public.eva_vendedor_venda_checar_produto(p_empresa_id,p_telefone,v_cpf,v_cnpj,v_product);
  if v_chk->>'status'='sem_funil' then
    raise exception 'Este produto ainda não tem funil de vendas nesta empresa.'
      using errcode='22023', hint='produto_sem_funil';
  end if;
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,notes,
      assigned_seller_id,position,routing_source)
  values (p_empresa_id,(v_chk->>'pipelineId')::uuid,(v_chk->>'stageId')::uuid,v_nome,v_chk->>'telefone',
      left(coalesce(btrim(p_observacao),''),2000),v_uid,0,
      case when v_origem='pap' then 'field_sale' end)
  returning id into v_lead;
  if coalesce(v_cpf,v_cnpj) is not null then
    perform public.eva_vendedor_venda_documento(p_empresa_id,v_lead,v_cpf,v_cnpj);
  end if;
  return jsonb_build_object('status','criado','leadId',v_lead,'productCode',v_product,
    'whatsappValidado',coalesce((v_chk->>'whatsappValidado')::boolean,false));
end; $$;
revoke all on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) to authenticated;

-- ── Planos por produto ──────────────────────────────────────────────────────────────────────
-- SECURITY INVOKER: respeita a RLS de eva_product_plans (leitura de quem está logado na EVA).
-- Preço é do servidor: a tela só mostra. monthlyCents de plano anual = preço anual / 12 (arredondado).
create or replace function public.eva_product_plans_list(p_empresa_id uuid)
returns jsonb language plpgsql stable security invoker set search_path='' as $$
begin
  if auth.uid() is null then
    raise exception 'Você precisa entrar para ver os planos.' using errcode='42501';
  end if;
  if not public.eva_vender_v1_enabled(p_empresa_id) then
    return jsonb_build_object('enabled',false,'items',jsonb_build_array());
  end if;
  return jsonb_build_object('enabled',true,'items',coalesce((
    select jsonb_agg(jsonb_build_object(
        'productCode',p.code,
        'planCode',pp.code,
        'label',pp.name,
        'monthlyCents',(case when pp.billing_interval='annual' then round(pp.price_cents/12.0) else pp.price_cents end)::integer,
        'billingInterval',pp.billing_interval,
        'status',pp.status)
      order by p.code, pp.sort_order, pp.code)
    from public.eva_product_plans pp
    join public.eva_products p on p.id=pp.product_id
    where pp.status='approved' and p.sales_enabled and p.status<>'retired'),
    jsonb_build_array()));
end; $$;
revoke all on function public.eva_product_plans_list(uuid) from public,anon,service_role;
grant execute on function public.eva_product_plans_list(uuid) to authenticated;

-- ── Fila de pós-venda do vendedor ───────────────────────────────────────────────────────────
-- Só lead do vendedor autenticado (crm_leads.assigned_seller_id = auth.uid()) e contratos que
-- nasceram desses leads (eva_finance_contracts.source_lead_id). Motivos:
--   retention_pending  pedido de retenção (RECORDED/OFFERED) do contrato
--   withdrawal_open    ainda dentro dos 7 dias de arrependimento (flag eva.patient_plan_withdrawal_period)
--   pix_overdue_3d     parcela pendente/vencida há 3 dias ou mais
--   renewal_30d        contrato ativo que acaba (fidelidade ou término) em até 30 dias
-- Motivo no_first_use_24h NÃO é calculado: o banco não guarda o primeiro uso do paciente/cliente
-- ligado ao contrato com confiança. O enum do contrato mantém o valor para quando existir o dado.
-- SECURITY DEFINER (justificativa): eva_finance_* tem RLS sem policy para o navegador e
-- private.eva_retention_requests é revogada de authenticated; o vendedor não lê nada disso direto.
-- O filtro por auth.uid() está dentro da consulta, nunca por parâmetro; search_path vazio; confere
-- empresa e flag; só lê; EXECUTE só para authenticated.
create or replace function public.eva_seller_postsale_queue(p_empresa_id uuid, p_limit integer default 20)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_today date:=(now() at time zone 'America/Sao_Paulo')::date;
  v_limit integer:=least(greatest(coalesce(p_limit,20),1),100);
  v_withdrawal boolean;
  v_items jsonb;
begin
  if v_uid is null or p_empresa_id is null or not coalesce(private.crm_has_empresa_access(p_empresa_id),false) then
    raise exception 'Você não tem acesso a esta empresa.' using errcode='42501';
  end if;
  if not private.eva_patient_plan_flag(p_empresa_id,'eva.vender_v1') then
    return jsonb_build_object('enabled',false,'items',jsonb_build_array());
  end if;
  v_withdrawal:=private.eva_patient_plan_withdrawal_enabled(p_empresa_id);

  with mine as (
    select l.id as lead_id, l.contact_name, pl.product_key
      from public.crm_leads l
      left join public.pipelines pl on pl.id=l.pipeline_id
     where l.empresa_id=p_empresa_id and l.assigned_seller_id=v_uid),
  ctr as (
    select c.id as contract_id, c.status, c.activated_at, c.fidelity_starts_on, c.ends_at, c.fidelity_ends_on,
           m.lead_id, m.contact_name, m.product_key
      from public.eva_finance_contracts c
      join mine m on m.lead_id=c.source_lead_id
     where c.empresa_id=p_empresa_id),
  sig as (
    select c.lead_id as lead_id, c.contact_name, c.product_key, 'retention_pending'::text as reason, 1 as prio,
           'Pedido de cancelamento aguardando retenção.'::text as detail, r.created_at as due_at
      from private.eva_retention_requests r
      join ctr c on c.contract_id=r.contract_id
     where r.empresa_id=p_empresa_id and r.status in ('RECORDED','OFFERED')
    union all
    select c.lead_id, c.contact_name, c.product_key, 'withdrawal_open', 2,
           'Dentro do prazo de arrependimento até '||to_char(coalesce(c.fidelity_starts_on,(c.activated_at at time zone 'America/Sao_Paulo')::date)+7,'DD/MM')||'.',
           ((coalesce(c.fidelity_starts_on,(c.activated_at at time zone 'America/Sao_Paulo')::date)+7)::timestamp at time zone 'America/Sao_Paulo')
      from ctr c
     where v_withdrawal and c.status='active'
       and coalesce(c.fidelity_starts_on,(c.activated_at at time zone 'America/Sao_Paulo')::date) is not null
       and v_today between coalesce(c.fidelity_starts_on,(c.activated_at at time zone 'America/Sao_Paulo')::date)
                       and coalesce(c.fidelity_starts_on,(c.activated_at at time zone 'America/Sao_Paulo')::date)+7
    union all
    select x.lead_id, x.contact_name, x.product_key, 'pix_overdue_3d', 3,
           'Parcela '||x.installment_number||' de R$ '||replace(to_char(x.amount_cents/100.0,'FM999999990.00'),'.',',')
             ||' vencida há '||(v_today-x.due_date)||' dias.',
           (x.due_date::timestamp at time zone 'America/Sao_Paulo')
      from (select distinct on (c.lead_id) c.lead_id, c.contact_name, c.product_key, i.installment_number,
                   i.amount_cents, i.due_date
              from public.eva_finance_installments i
              join ctr c on c.contract_id=i.contract_id
             where i.empresa_id=p_empresa_id and i.status in ('pending','overdue')
               and i.due_date<=v_today-3 and c.status in ('active','suspended')
             order by c.lead_id, i.due_date, i.installment_number) x
    union all
    select c.lead_id, c.contact_name, c.product_key, 'renewal_30d', 4,
           'Contrato termina em '||(coalesce(c.fidelity_ends_on,c.ends_at)-v_today)||' dias.',
           (coalesce(c.fidelity_ends_on,c.ends_at)::timestamp at time zone 'America/Sao_Paulo')
      from ctr c
     where c.status='active' and coalesce(c.fidelity_ends_on,c.ends_at) between v_today and v_today+30),
  ranked as (
    select s.*, row_number() over (partition by s.lead_id order by s.prio, s.due_at) as rn from sig s),
  topn as (
    select * from ranked where rn=1 order by prio, due_at nulls last limit v_limit)
  select coalesce(jsonb_agg(jsonb_build_object(
      'leadId',t.lead_id,'contactName',t.contact_name,'productCode',t.product_key,
      'reason',t.reason,'detail',t.detail,'dueAt',t.due_at) order by t.prio, t.due_at),jsonb_build_array())
    into v_items from topn t;

  return jsonb_build_object('enabled',true,'items',v_items);
end; $$;
revoke all on function public.eva_seller_postsale_queue(uuid,integer) from public,anon,service_role;
grant execute on function public.eva_seller_postsale_queue(uuid,integer) to authenticated;

commit;
