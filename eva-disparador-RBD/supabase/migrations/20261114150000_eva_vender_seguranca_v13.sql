-- Eva Vende V1.3-SEC: correções da revisão de segurança do portal do vendedor.
-- Só aditiva/compensatória. Sem pg_cron, sem Edge, sem secret, sem flag nova, sem mensagem enviada.
--
--   1. ALTO: agente de onboarding. O agente J de cada empresa passa a ser o registrado em
--      private.eva_vender_onboarding_agents (semeada com o agente oficial: o mais antigo com o
--      marcador VENDER_ONBOARDING_AGENT). private.eva_vender_onboarding_agent_for só escolhe esse.
--      Gatilho em public.agents recusa, para authenticated/anon, gravar o marcador ou mudar
--      restrictions/prompt_compiled de agente marcado (service_role e postgres passam).
--      public.eva_vender_onboarding_agent_ensure grava/reaproveita a linha e deixa de ser
--      executável pelo authenticated (o gatilho recusaria; ninguém no app a chama).
--   2. MÉDIO: authenticated/anon não trocam contact_number de lead de campo (routing_source =
--      field_sale ou prova de origem field_sale em private.eva_seller_sale_provenance). 42501.
--   3. MÉDIO: public.eva_vendedor_venda_criar (7 argumentos; a de 5 não aceita origem) recusa
--      p_origem = 'pap' sem a flag eva.vender_campo da empresa ou sem perfil ativo work_mode =
--      'field' em private.eva_sales_seller_profiles. Não exige missão ativa.
--   4. MÉDIO: retenção de coordenadas (90 dias) sem pg_cron: gatilho AFTER INSERT em
--      public.eva_field_checkins anula lat/lng antigos da mesma empresa (lote limitado, índice
--      parcial) e private.eva_field_coords_purge(empresa) faz o expurgo completo, idempotente.
--   5. BAIXO: primeiro nome do cliente e do vendedor na mensagem de auditoria passa por filtro
--      (letras com acento, espaço, hífen, apóstrofo; até 30); vazio vira "cliente"/"seu vendedor".
--   6. BAIXO: eva_field_flag_on, eva_field_can_manage e eva_field_mission_team (DEFINER) devolvem
--      falso/nulo quando auth.uid() não tem acesso à empresa (private.crm_has_empresa_access),
--      exceto service_role.
--   7. BLOQUEIA VENDA (RLS de franquia, área sensível, revisão humana):
--      private.crm_franchise_lead_visible passa a devolver true quando quem lê é o próprio vendedor
--      do lead (assigned_seller_id = auth.uid()) da mesma empresa (a checagem crm_has_empresa_access
--      vem antes). Justificativa: o ramo "own-only" (franchise.own.read sem franchise.read.all)
--      exigia vínculo em private.eva_lead_commercial_assignments e escondia do vendedor os leads
--      atribuídos a ele (a policy RESTRICTIVE crm_franchise_lead_read_scope de crm_leads usa essa
--      função). O dono do lead não ganha acesso a lead de outro vendedor nem de outra empresa; todas
--      as chamadas passam o assigned_seller_id da própria linha. O resto do corpo não muda.
--
-- SECURITY DEFINER (justificativa): as funções private abaixo leem/gravam tabelas sem GRANT para o
-- navegador (registro do agente J, prova de origem, check-ins/visitas de outros vendedores) e
-- autorizam por dentro; search_path vazio; EXECUTE só para quem precisa. Nenhum DEFINER público novo.
begin;

-- ── 1. Agente J registrado por empresa ───────────────────────────────────────────────────
create table if not exists private.eva_vender_onboarding_agents (
  empresa_id uuid primary key references public.crm_empresas(id) on delete cascade,
  agent_id uuid not null references public.agents(id) on delete cascade,
  created_at timestamptz not null default now()
);
comment on table private.eva_vender_onboarding_agents is
  'Agente J (auditoria de venda e onboarding) oficial de cada empresa. Só o servidor grava.';
alter table private.eva_vender_onboarding_agents enable row level security;
revoke all on table private.eva_vender_onboarding_agents from public, anon, authenticated;
grant select, insert, update on table private.eva_vender_onboarding_agents to service_role;
drop policy if exists eva_vender_onboarding_agents_service on private.eva_vender_onboarding_agents;
create policy eva_vender_onboarding_agents_service on private.eva_vender_onboarding_agents
  for all to service_role using (true) with check (true);

-- Semeia com o agente oficial existente (o mais antigo com o marcador em cada empresa).
insert into private.eva_vender_onboarding_agents (empresa_id, agent_id)
select distinct on (agent.empresa_id) agent.empresa_id, agent.id
  from public.agents agent
 where agent.restrictions = 'VENDER_ONBOARDING_AGENT' and agent.empresa_id is not null
 order by agent.empresa_id, agent.created_at, agent.id
on conflict (empresa_id) do nothing;

-- Gatilho: o navegador não marca agente como J, não apaga o agente J e só muda o status dele.
-- SECURITY INVOKER de propósito: precisa ver o current_user de quem grava (mesmo padrão de
-- private.eva_crm_lead_field_sale_guard). Dentro de RPC DEFINER o current_user é o dono e passa.
create or replace function private.eva_vender_onboarding_agent_guard()
returns trigger language plpgsql security invoker set search_path = '' as $$
begin
  if current_user in ('authenticated', 'anon') then
    if tg_op = 'INSERT' and new.restrictions = 'VENDER_ONBOARDING_AGENT' then
      raise exception 'O agente de auditoria e onboarding só é criado pelo servidor.'
        using errcode = '42501', hint = 'onboarding_agent_server_only';
    end if;
    -- Agente J existente: o navegador não apaga e só pode mudar o status (ligar/desligar);
    -- texto ao cliente (followup_*), prompt, tipo, marcador e o resto ficam com o servidor.
    if tg_op = 'DELETE' and old.restrictions = 'VENDER_ONBOARDING_AGENT' then
      raise exception 'O agente de auditoria e onboarding só é alterado pelo servidor.'
        using errcode = '42501', hint = 'onboarding_agent_server_only';
    end if;
    if tg_op = 'UPDATE' and (
         (new.restrictions = 'VENDER_ONBOARDING_AGENT'
           and old.restrictions is distinct from 'VENDER_ONBOARDING_AGENT')
         or (old.restrictions = 'VENDER_ONBOARDING_AGENT'
           and (pg_catalog.to_jsonb(new) - 'status' - 'updated_at')
             is distinct from (pg_catalog.to_jsonb(old) - 'status' - 'updated_at'))) then
      raise exception 'O agente de auditoria e onboarding só é alterado pelo servidor.'
        using errcode = '42501', hint = 'onboarding_agent_server_only';
    end if;
  end if;
  if tg_op = 'DELETE' then
    return old;
  end if;
  return new;
end $$;
revoke all on function private.eva_vender_onboarding_agent_guard()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_vender_onboarding_agent_guard on public.agents;
create trigger eva_vender_onboarding_agent_guard
  before insert or update or delete on public.agents
  for each row execute function private.eva_vender_onboarding_agent_guard();

-- Mesmo corpo de 20261111300000; delta: lê/grava o registro e EXECUTE só do service_role.
-- SECURITY INVOKER: quem chama (service_role, postgres) grava no registro e em public.agents.
create or replace function public.eva_vender_onboarding_agent_ensure(
  p_empresa_id uuid, p_user_id uuid default null
)
returns uuid
language plpgsql
volatile
security invoker
set search_path = ''
as $$
declare
  v_id uuid;
  v_user uuid := coalesce(p_user_id, auth.uid());
begin
  if p_empresa_id is null or v_user is null then
    raise exception 'onboarding_agente_dados_invalidos' using errcode = '22023';
  end if;
  select reg.agent_id into v_id
    from private.eva_vender_onboarding_agents reg
   where reg.empresa_id = p_empresa_id;
  if v_id is not null then
    return v_id;
  end if;
  select agent.id into v_id
    from public.agents agent
   where agent.empresa_id = p_empresa_id and agent.restrictions = 'VENDER_ONBOARDING_AGENT'
   order by agent.created_at
   limit 1;
  if v_id is null then
    insert into public.agents (
      user_id, empresa_id, name, type, status, prompt_compiled, custom_prompt_enabled,
      followup_start_message, followup_max, followup_interval_minutes, restrictions, crm_enabled
    ) values (
      v_user, p_empresa_id, 'Eva Auditoria de Venda e Onboarding', 'receptive', 'inactive',
      public.eva_vender_onboarding_prompt(),
      true, 0, 0, 0, 'VENDER_ONBOARDING_AGENT', false
    )
    returning id into v_id;
  end if;
  insert into private.eva_vender_onboarding_agents (empresa_id, agent_id)
  values (p_empresa_id, v_id)
  on conflict (empresa_id) do nothing;
  select reg.agent_id into v_id
    from private.eva_vender_onboarding_agents reg
   where reg.empresa_id = p_empresa_id;
  return v_id;
end;
$$;
revoke all on function public.eva_vender_onboarding_agent_ensure(uuid, uuid) from public, anon, authenticated;
grant execute on function public.eva_vender_onboarding_agent_ensure(uuid, uuid) to service_role;

-- Mesmo corpo de 20261111300000; delta: o agente tem de ser o registrado da empresa.
create or replace function private.eva_vender_onboarding_agent_for(p_empresa_id uuid, p_lead_id uuid)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select agent.id
    from public.agents agent
   where p_empresa_id is not null and p_lead_id is not null
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_agente_onboarding')
     and agent.empresa_id = p_empresa_id
     and agent.id = (select reg.agent_id from private.eva_vender_onboarding_agents reg
                      where reg.empresa_id = p_empresa_id)
     and agent.restrictions = 'VENDER_ONBOARDING_AGENT'
     and agent.status = 'active' and agent.type = 'receptive'
     and exists (
       select 1 from private.eva_sale_audits c
        where c.empresa_id = p_empresa_id and c.status = 'reserved'
          and c.reserved_at > now() - interval '30 days'
          and c.lead_id in (select family from private.eva_customer_lead_family(p_empresa_id, p_lead_id) family)
          and not exists (
            select 1 from public.eva_event_ledger e
             where e.empresa_id = c.empresa_id and e.aggregate_id = c.id
               and e.event_type in ('sale_audit.denied', 'sale_audit.not_recognized', 'sale_audit.opted_out',
                                'sale_audit.handoff_requested', 'sale_audit.health_alert',
                                'onboarding.completed')))
   order by agent.created_at
   limit 1;
$$;
revoke all on function private.eva_vender_onboarding_agent_for(uuid, uuid)
  from public, anon, authenticated, service_role;

-- ── 2. Telefone de lead de campo só pelo servidor ────────────────────────────────────────
-- O WHEN do gatilho roda com o current_user de quem grava (authenticated/anon vindo do navegador;
-- dono da função dentro de RPC DEFINER), e a função é DEFINER para ler a prova privada.
create or replace function private.eva_crm_lead_field_phone_guard()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if old.routing_source = 'field_sale'
     or exists (select 1 from private.eva_seller_sale_provenance proof
                 where proof.lead_id = old.id and proof.origin = 'field_sale') then
    raise exception 'O telefone de uma venda de campo não pode ser trocado por aqui. Peça ao supervisor.'
      using errcode = '42501', hint = 'field_sale_phone_locked';
  end if;
  return new;
end $$;
revoke all on function private.eva_crm_lead_field_phone_guard()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_crm_lead_field_phone_guard on public.crm_leads;
create trigger eva_crm_lead_field_phone_guard
  before update of contact_number on public.crm_leads
  for each row
  when (new.contact_number is distinct from old.contact_number
        and current_user in ('authenticated', 'anon'))
  execute function private.eva_crm_lead_field_phone_guard();

-- ── 3. Origem pap só para vendedor de campo ──────────────────────────────────────────────
-- Mesmo corpo de 20261113000000 (7 argumentos); delta: recusa pap sem flag/perfil field.
-- SECURITY DEFINER (justificativa): a mesma de 20261113000000 (grava a prova privada na mesma
-- transação do lead; checagens da policy no corpo); search_path vazio; EXECUTE só authenticated.
create or replace function public.eva_vendedor_venda_criar(
  p_empresa_id uuid, p_nome text, p_telefone text, p_documento text, p_observacao text,
  p_product_code text, p_origem text default null)
returns jsonb language plpgsql volatile security definer set search_path='' as $$
declare
  v_uid uuid:=auth.uid();
  v_nome text:=btrim(coalesce(p_nome,''));
  v_doc text:=regexp_replace(upper(coalesce(p_documento,'')),'[^0-9A-Z]','','g');
  v_product text:=upper(btrim(coalesce(nullif(btrim(p_product_code),''),'MOBIMEDICAL')));
  v_origem text:=lower(btrim(coalesce(p_origem,'')));
  v_cpf text; v_cnpj text; v_chk jsonb; v_lead uuid; v_pipeline uuid; v_stage uuid;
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
  -- A checar_produto confere login, vínculo com a empresa e flags (42501/0A000) antes de tudo.
  v_chk:=public.eva_vendedor_venda_checar_produto(p_empresa_id,p_telefone,v_cpf,v_cnpj,v_product);
  if v_chk->>'status'='sem_funil' then
    raise exception 'Este produto ainda não tem funil de vendas nesta empresa.'
      using errcode='22023', hint='produto_sem_funil';
  end if;
  if v_chk->>'status'<>'livre' then
    return v_chk;
  end if;
  -- V1.3: origem pap só para vendedor de campo (perfil ativo work_mode = field) com o modo Campo
  -- (eva.vender_campo) ligado na empresa. Não exige missão ativa.
  if v_origem='pap' and not (
       coalesce(private.eva_chips_flag(p_empresa_id,'eva.vender_campo'),false)
       and exists (select 1 from private.eva_sales_seller_profiles sp
                    where sp.empresa_id=p_empresa_id and sp.seller_user_id=v_uid
                      and sp.active and sp.work_mode='field')) then
    raise exception 'Venda porta a porta só para vendedor de campo com o modo Campo ligado na empresa.'
      using errcode='42501', hint='origem_pap_nao_permitida';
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
  v_pipeline:=(v_chk->>'pipelineId')::uuid;
  v_stage:=(v_chk->>'stageId')::uuid;
  -- O que a RLS fazia no insert do INVOKER: funil e etapa da própria empresa, papel seller com
  -- acesso ao funil (ou admin) e o lead atribuído a quem chama (v_uid, abaixo).
  if not exists (select 1 from public.pipeline_stages s
                   join public.pipelines p on p.id=s.pipeline_id
                  where s.id=v_stage and p.id=v_pipeline and p.empresa_id=p_empresa_id)
     or not coalesce(private.crm_has_empresa_access(p_empresa_id),false)
     or not (
       (coalesce(private.has_role(v_uid,'seller'::public.app_role),false)
         and coalesce(private.can_access_pipeline(v_uid,v_pipeline),false))
       or coalesce(private.has_role(v_uid,'admin'::public.app_role),false)) then
    raise exception 'Você não tem permissão para criar venda neste funil.' using errcode='42501';
  end if;
  insert into public.crm_leads(empresa_id,pipeline_id,stage_id,contact_name,contact_number,notes,
      assigned_seller_id,position,routing_source)
  values (p_empresa_id,v_pipeline,v_stage,v_nome,v_chk->>'telefone',
      left(coalesce(btrim(p_observacao),''),2000),v_uid,0,
      case when v_origem='pap' then 'field_sale' end)
  returning id into v_lead;
  insert into private.eva_seller_sale_provenance(lead_id,empresa_id,seller_id,origin)
  values (v_lead,p_empresa_id,v_uid,case when v_origem='pap' then 'field_sale' else 'seller_portal' end);
  if coalesce(v_cpf,v_cnpj) is not null then
    perform public.eva_vendedor_venda_documento(p_empresa_id,v_lead,v_cpf,v_cnpj);
  end if;
  return jsonb_build_object('status','criado','leadId',v_lead,'productCode',v_product,
    'whatsappValidado',coalesce((v_chk->>'whatsappValidado')::boolean,false));
end; $$;
revoke all on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) from public,anon,service_role;
grant execute on function public.eva_vendedor_venda_criar(uuid,text,text,text,text,text,text) to authenticated;

-- ── 4. Retenção de coordenadas (90 dias) sem pg_cron ─────────────────────────────────────
create index if not exists eva_field_checkins_coords_retention_idx
  on public.eva_field_checkins (empresa_id, at)
  where lat is not null or lng is not null;
create index if not exists eva_field_visits_coords_retention_idx
  on public.eva_field_visits (empresa_id, (coalesce(checkin_at, created_at)))
  where lat is not null or lng is not null;

-- Expurgo completo de uma empresa (idempotente): devolve quantas linhas perderam a coordenada.
create or replace function private.eva_field_coords_purge(p_empresa_id uuid)
returns integer language plpgsql volatile security definer set search_path = '' as $$
declare
  v_checkins integer;
  v_visits integer;
begin
  if p_empresa_id is null then
    raise exception 'Informe a empresa.' using errcode = '22023';
  end if;
  update public.eva_field_checkins c set lat = null, lng = null
   where c.empresa_id = p_empresa_id and c.at < now() - interval '90 days'
     and (c.lat is not null or c.lng is not null);
  get diagnostics v_checkins = row_count;
  update public.eva_field_visits v set lat = null, lng = null
   where v.empresa_id = p_empresa_id and coalesce(v.checkin_at, v.created_at) < now() - interval '90 days'
     and (v.lat is not null or v.lng is not null);
  get diagnostics v_visits = row_count;
  return v_checkins + v_visits;
end $$;
revoke all on function private.eva_field_coords_purge(uuid) from public, anon, authenticated, service_role;
grant execute on function private.eva_field_coords_purge(uuid) to service_role;

-- A cada check-in, um lote pequeno (200) de coordenadas vencidas da mesma empresa é anulado.
create or replace function private.eva_field_checkins_coords_retention()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  update public.eva_field_checkins c set lat = null, lng = null
   where c.id in (
     select old_c.id from public.eva_field_checkins old_c
      where old_c.empresa_id = new.empresa_id and old_c.at < now() - interval '90 days'
        and (old_c.lat is not null or old_c.lng is not null)
      limit 200);
  update public.eva_field_visits v set lat = null, lng = null
   where v.id in (
     select old_v.id from public.eva_field_visits old_v
      where old_v.empresa_id = new.empresa_id
        and coalesce(old_v.checkin_at, old_v.created_at) < now() - interval '90 days'
        and (old_v.lat is not null or old_v.lng is not null)
      limit 200);
  return null;
end $$;
revoke all on function private.eva_field_checkins_coords_retention()
  from public, anon, authenticated, service_role;

drop trigger if exists eva_field_checkins_coords_retention on public.eva_field_checkins;
create trigger eva_field_checkins_coords_retention
  after insert on public.eva_field_checkins
  for each row execute function private.eva_field_checkins_coords_retention();

-- ── 5. Nome seguro na mensagem de auditoria ──────────────────────────────────────────────
-- Primeiro nome com só letras (com acento), espaço, hífen e apóstrofo, até 30; vazio = null.
create or replace function private.eva_vender_first_name_safe(p_name text)
returns text language sql immutable security invoker set search_path = '' as $$
  select nullif(btrim(left(btrim(regexp_replace(
    split_part(btrim(coalesce(p_name, '')), ' ', 1),
    '[^A-Za-zÀ-ÖØ-öø-ÿ'' -]', '', 'g')), 30)), '');
$$;
revoke all on function private.eva_vender_first_name_safe(text) from public, anon, authenticated;
grant execute on function private.eva_vender_first_name_safe(text) to service_role;

-- Mesmos corpos de 20261113200000; delta: nome pelo filtro e "cliente"/"seu vendedor" no vazio.
-- SECURITY DEFINER (justificativa): a mesma de 20261113200000 (lê lead, perfil e proposta/venda
-- privadas); fica em private, sem GRANT.
create or replace function private.eva_product_audit_text(p_audit_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  a private.eva_sale_audits;
  v_first text;
  v_seller text;
  v_seller_id uuid;
  v_product text;
  v_plan text;
  v_amount bigint;
  v_pay text;
  v_line text;
  v_sale text;
begin
  select * into a from private.eva_sale_audits audit
   where audit.id = p_audit_id and audit.product_source_id is not null;
  if not found then return null; end if;
  select initcap(private.eva_vender_first_name_safe(lead.contact_name)) into v_first
    from public.crm_leads lead where lead.id = a.lead_id;
  v_first := coalesce(v_first, 'cliente');
  if a.product_kind = 'product_proposal' then
    select product.name, coalesce(plan.name, pp.plan_snapshot ->> 'name'),
           coalesce(pp.monthly_amount_cents, plan.price_cents), pp.seller_user_id
      into v_product, v_plan, v_amount, v_seller_id
      from private.eva_product_proposals pp
      join public.eva_products product on product.id = pp.product_id
      left join public.eva_product_plans plan on plan.id = pp.product_plan_id
     where pp.id = a.product_source_id;
  else
    select product.name, coalesce(plan.name, ps.plan_code), plan.price_cents, ps.seller_user_id
      into v_product, v_plan, v_amount, v_seller_id
      from private.eva_product_sales ps
      join public.eva_products product on product.id = ps.product_id
      left join public.eva_product_plans plan on plan.id = ps.plan_id
     where ps.id = a.product_source_id;
    v_pay := 'pago por PIX recorrente';
  end if;
  if v_product is null or coalesce(v_amount, 0) <= 0 then return null; end if;
  select private.eva_vender_first_name_safe(profile.name) into v_seller
    from public.profiles profile where profile.id = coalesce(v_seller_id, a.actor_id);
  v_seller := coalesce(v_seller, 'seu vendedor');
  v_line := 'o plano ' || coalesce(v_plan, 'contratado')
    || ', por ' || private.eva_sales_proposal_brl(v_amount) || ' por mês'
    || coalesce(', ' || v_pay, '');
  v_sale := case a.origin
    when 'seller_portal' then case when v_seller is not null
      then 'Você acabou de contratar com ' || v_seller || ' ' || v_line || '.'
      else 'Você acabou de contratar com a nossa equipe ' || v_line || '.' end
    when 'field_sale' then case when v_seller is not null
      then 'Você acabou de contratar com ' || v_seller || ', no atendimento presencial, ' || v_line || '.'
      else 'Você acabou de contratar no atendimento presencial ' || v_line || '.' end
    when 'manual' then case when v_seller is not null
      then 'Registramos a sua contratação com ' || v_seller || ': ' || v_line || '.'
      else 'Registramos a sua contratação pela Yatta: ' || v_line || '.' end
    else 'Recebemos a sua contratação pela Yatta: ' || v_line || '.'
  end;
  return concat_ws(E'\n',
    'Oi' || coalesce(', ' || v_first, '') || '! Aqui é a Eva, da ' || v_product || ', conferindo a sua contratação.',
    v_sale,
    'Responda SIM para confirmar ou NÃO RECONHEÇO. Para não receber mais, responda SAIR.');
end;
$$;
revoke all on function private.eva_product_audit_text(uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sale_audit_text(p private.eva_sales_proposals, p_origin text)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_first text;
  v_seller text;
  v_plan text;
  v_sale text;
begin
  select initcap(private.eva_vender_first_name_safe(lead.contact_name)) into v_first
    from public.crm_leads lead where lead.id = p.lead_id;
  v_first := coalesce(v_first, 'cliente');
  select private.eva_vender_first_name_safe(profile.name) into v_seller
    from public.profiles profile where profile.id = p.seller_user_id;
  v_seller := coalesce(v_seller, 'seu vendedor');
  v_plan := 'o plano ' || coalesce(private.eva_sales_proposal_content(p) ->> 'planLabel', p.plan_code)
    || ', por ' || private.eva_sales_proposal_brl(p.monthly_amount_cents) || ' por mês, '
    || case when p.billing_mode = 'POSTPAID' then 'pago por fatura mensal' else 'pago por PIX' end;
  v_sale := case p_origin
    when 'seller_portal' then case when v_seller is not null
      then 'Você acabou de contratar com ' || v_seller || ' ' || v_plan || '.'
      else 'Você acabou de contratar com a nossa equipe ' || v_plan || '.' end
    when 'field_sale' then case when v_seller is not null
      then 'Você acabou de contratar com ' || v_seller || ', no atendimento presencial, ' || v_plan || '.'
      else 'Você acabou de contratar no atendimento presencial ' || v_plan || '.' end
    when 'manual' then case when v_seller is not null
      then 'Registramos a sua contratação com ' || v_seller || ': ' || v_plan || '.'
      else 'Registramos a sua contratação pela Yatta: ' || v_plan || '.' end
    else 'Recebemos a sua contratação pela Yatta: ' || v_plan || '.'
  end;
  -- Flag eva.vender_auditoria_sem_link: a confirmação é a resposta SIM, sem link (o worker aceita o
  -- texto sem {{link}} só para a auditoria). Desligada: texto de sempre, com o link.
  if private.eva_chips_flag(p.empresa_id, 'eva.vender_auditoria_sem_link') then
    return concat_ws(E'\n',
      'Oi' || coalesce(', ' || v_first, '') || '! Aqui é a Eva, da MobiMedical, conferindo a sua contratação.',
      v_sale,
      'Responda SIM para confirmar ou NÃO RECONHEÇO. Para não receber mais, responda SAIR.');
  end if;
  return concat_ws(E'\n',
    'Oi' || coalesce(', ' || v_first, '') || '! Aqui é a Eva, da MobiMedical, conferindo a sua contratação.',
    v_sale,
    'Para confirmar, toque no link: {{link}}',
    'Não reconhece esta compra? Responda NÃO RECONHEÇO.',
    'Para não receber mais mensagens, responda SAIR.');
end;
$$;
revoke all on function private.eva_sale_audit_text(private.eva_sales_proposals, text)
  from public, anon, authenticated, service_role;

-- ── 6. Helpers DEFINER do Campo só respondem sobre a empresa de quem chama ───────────────
-- Mesmos corpos de 20261111100000; delta: acesso à empresa (private.crm_has_empresa_access) ou
-- service_role. SECURITY DEFINER (justificativa): a mesma de 20261111100000 (policies sem
-- recursão; devolvem só boolean/uuid e conferem auth.uid()).
create or replace function public.eva_field_flag_on(p_empresa_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (coalesce((select auth.jwt()) ->> 'role', '') = 'service_role'
          or coalesce(private.crm_has_empresa_access(p_empresa_id), false))
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_campo');
$$;

create or replace function public.eva_field_can_manage(p_empresa_id uuid, p_team_id uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select (coalesce((select auth.jwt()) ->> 'role', '') = 'service_role'
          or coalesce(private.crm_has_empresa_access(p_empresa_id), false))
     and public.eva_field_flag_on(p_empresa_id) and exists (
    select 1 from public.commercial_teams t
     where t.id = p_team_id and t.empresa_id = p_empresa_id
       and ((select auth.uid()) in (t.supervisor_user_id, t.manager_user_id, t.franchise_user_id)
         or exists (select 1 from public.crm_empresa_members m
                     where m.empresa_id = t.empresa_id and m.user_id = (select auth.uid())
                       and m.active and m.role in ('admin', 'operator'))
         or private.has_role((select auth.uid()), 'admin'::public.app_role)));
$$;

create or replace function public.eva_field_mission_team(p_mission_id uuid)
returns uuid language sql stable security definer set search_path = '' as $$
  select x.team_id from public.eva_field_missions x
   where x.id = p_mission_id
     and (coalesce((select auth.jwt()) ->> 'role', '') = 'service_role'
          or coalesce(private.crm_has_empresa_access(x.empresa_id), false));
$$;
revoke all on function public.eva_field_flag_on(uuid) from public, anon;
revoke all on function public.eva_field_can_manage(uuid, uuid) from public, anon;
revoke all on function public.eva_field_mission_team(uuid) from public, anon;
grant execute on function public.eva_field_flag_on(uuid), public.eva_field_can_manage(uuid, uuid),
  public.eva_field_mission_team(uuid) to authenticated, service_role;

-- ── 7. RLS de franquia: o vendedor do lead vê o próprio lead ─────────────────────────────
-- Mesmo corpo de 20261015060500 (definição atual em produção); delta: retorno antecipado para
-- assigned_seller_id = auth.uid() logo depois de crm_has_empresa_access. Justificativa no cabeçalho.
-- SECURITY DEFINER (justificativa): a mesma de 20261015060500 (lê vínculos e unidades privadas).
-- padrao-eva: nome-livre redefine a função legada private.crm_franchise_lead_visible (mesmo nome, mesma assinatura).
create or replace function private.crm_franchise_lead_visible(p_empresa_id uuid,p_lead_id uuid,p_assigned_seller_id uuid,p_business_unit_id uuid default null)
returns boolean language plpgsql stable security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_own boolean; v_all boolean;
begin
 if coalesce(auth.jwt()->>'role','')='service_role' then return true; end if;
 if v_user is null or not private.crm_has_empresa_access(p_empresa_id) then return false; end if;
 -- V1.3 (item 7): o vendedor do lead sempre enxerga o próprio lead da mesma empresa (a checagem
 -- de empresa acima já passou), mesmo sem vínculo em eva_lead_commercial_assignments.
 if p_assigned_seller_id is not null and p_assigned_seller_id = v_user then return true; end if;
 v_own:=private.eva_has_capability(p_empresa_id,v_user,'franchise.own.read');
 v_all:=private.eva_has_capability(p_empresa_id,v_user,'franchise.read.all');
 if p_business_unit_id is not null then
  if not private.eva_business_unit_can_access_scoped(p_empresa_id,v_user,p_business_unit_id,'franchise.read.all','franchise.own.read')
   and not private.crm_is_empresa_admin(p_empresa_id) and not private.eva_finance_is_c_level(p_empresa_id) then return false; end if;
  return (
   exists(select 1 from private.eva_lead_commercial_assignments a
    join private.eva_business_units unit on unit.id=a.franchise_business_unit_id
     and unit.empresa_id=a.empresa_id and unit.active
     and unit.unit_type in ('franchise_external','franchise_like')
    where a.empresa_id=p_empresa_id and a.lead_id=p_lead_id and a.active
     and a.franchise_business_unit_id=p_business_unit_id and a.seller_user_id=p_assigned_seller_id)
   or private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,p_business_unit_id)
   or (
    (private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id)
     or v_all or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read'))
    and exists(select 1 from public.crm_leads l
     join public.crm_lead_intake_queues q on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id) and q.empresa_id=l.empresa_id and q.active
     join private.eva_business_units u on u.id=p_business_unit_id and u.empresa_id=q.empresa_id
      and u.source_commercial_team_id=q.commercial_team_id and u.active
      and u.unit_type in ('franchise_external','franchise_like')
     where l.id=p_lead_id and l.empresa_id=p_empresa_id
      and ((l.lead_queue_id=q.id and l.assigned_seller_id is null) or l.claimed_from_queue_id=q.id)
      and (select count(*) from private.eva_business_units mapped where mapped.empresa_id=q.empresa_id
       and mapped.source_commercial_team_id=q.commercial_team_id)=1)
   )
  );
 end if;
 if v_own and not v_all and not private.crm_is_empresa_admin(p_empresa_id) and not private.eva_finance_is_c_level(p_empresa_id) then
  -- Own-only actors need a canonical active franchise unit for every lead.
  -- The assignment table has a unique lead_id, so this is a single unit binding.
  return exists(select 1 from private.eva_lead_commercial_assignments a
   join private.eva_business_units unit on unit.id=a.franchise_business_unit_id
    and unit.empresa_id=a.empresa_id and unit.active
    and unit.unit_type in ('franchise_external','franchise_like')
   where a.empresa_id=p_empresa_id and a.lead_id=p_lead_id and a.active
    and a.seller_user_id=p_assigned_seller_id
    and private.eva_business_unit_can_access_scoped(p_empresa_id,v_user,a.franchise_business_unit_id,'franchise.read.all','franchise.own.read'))
   or private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null);
 end if;
 if v_all or private.crm_is_empresa_admin(p_empresa_id) or private.eva_finance_is_c_level(p_empresa_id)
   or private.eva_has_capability(p_empresa_id,v_user,'finance.management.read') then
  return true;
 end if;
 -- A company member without global franchise access may see a franchise queue
 -- lead only through active membership in its uniquely mapped, accessible unit.
 -- Classify a queue as franchise-scoped only from canonical franchise evidence:
 -- the commercial team's franchise owner or a franchise unit mapping (including
 -- inactive mappings). Unclassified/internal queues retain their normal company
 -- access. The visibility helper then validates active, unique scope.
 if exists(select 1 from public.crm_leads l
   join public.crm_lead_intake_queues q on q.id=coalesce(l.lead_queue_id,l.claimed_from_queue_id)
    and q.empresa_id=l.empresa_id
   left join public.commercial_teams team on team.id=q.commercial_team_id and team.empresa_id=q.empresa_id
   where l.empresa_id=p_empresa_id and l.id=p_lead_id
    and ((l.lead_queue_id=q.id and l.assigned_seller_id is null)
      or (l.claimed_from_queue_id=q.id and l.assigned_seller_id is not null))
    and (team.franchise_user_id is not null
      or exists(select 1 from private.eva_business_units mapped
       where mapped.empresa_id=q.empresa_id
        and mapped.source_commercial_team_id=q.commercial_team_id
        and mapped.unit_type in ('franchise_external','franchise_like')))) then
  return private.crm_franchise_queue_lead_visible(p_empresa_id,p_lead_id,null);
 end if;
 return true;
end
$$;
revoke all on function private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function private.crm_franchise_lead_visible(uuid,uuid,uuid,uuid) to authenticated,service_role;

commit;
