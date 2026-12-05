-- Eva Vende V1.1: auditoria de venda só para venda do PAP (campo), não para o funil.
--
-- Decisão do dono (09/11, por escrito, via coordenação): "o agente de auditoria só serve para vendas
-- realizadas pelo PAP, não pelo funil". Até aqui a auditoria valia para toda origem <> whatsapp_eva
-- (20261111250000 e 20261113200000).
--
-- Venda do PAP: origem field_sale (inbound com código do vendedor, QR "Fale com a Eva"), ou origem
-- seller_portal/manual cujo vendedor tem private.eva_sales_seller_profiles.work_mode = 'field' e
-- perfil ativo (tela Campo "Venda na porta" ou Nova venda, que gravam seller_portal). Vendedor interno
-- ou home office pelo portal é funil: não audita. whatsapp_eva, import e partner_api nunca auditam.
--
-- O que muda (aditivo; as flags continuam desligadas):
--   1. Parâmetros por empresa no config da flag eva.vender_primeiro_contato: audit_origins (array de
--      texto, padrão ["field_sale"]) e audit_field_sellers (padrão true). enabled e os outros campos
--      da flag não mudam.
--   2. private.eva_sale_audit_origins(empresa): lista efetiva (override da empresa, senão o padrão),
--      só com field_sale, seller_portal, manual e other; vazia/ausente/inválida = ["field_sale"].
--      private.eva_sale_audit_seller_mode(empresa, lead, vendedor): work_mode do vendedor ativo
--      (quem pediu, senão o dono do lead, senão o da prova de origem).
--      private.eva_sale_audit_applies(empresa, lead, origem, vendedor): a regra única, usada pela
--      enqueue e pelo gatilho.
--   3. private.eva_sale_audit_enqueue: mesmo corpo de 20261113200000 + devolve status
--      origin_not_audited quando a regra não se aplica. Assinatura e grants iguais.
--   4. private.eva_vender_sale_audit_trigger: mesmo corpo de 20261113200000 + quando a regra não se
--      aplica, grava sale_audit.skipped_origin (origin, sellerWorkMode) no eva_event_ledger.
--
-- Não toca provedor, segredo, Edge Function, pg_cron nem runtime env. Nenhum dado existente muda além
-- do config padrão da flag (só acrescenta as duas chaves).
-- Rollback: forward-fix (audit_origins/audit_field_sellers no override da empresa).

begin;

-- ── 1. Parâmetros no config padrão da flag ───────────────────────────────────────────────
-- dono: Ederson
update private.eva_feature_flag_defaults
   set config = coalesce(config, '{}'::jsonb)
     || case when coalesce(config, '{}'::jsonb) ? 'audit_origins' then '{}'::jsonb
             else jsonb_build_object('audit_origins', jsonb_build_array('field_sale')) end
     || case when coalesce(config, '{}'::jsonb) ? 'audit_field_sellers' then '{}'::jsonb
             else jsonb_build_object('audit_field_sellers', true) end
 where flag_key = 'eva.vender_primeiro_contato';

-- ── 2. Regra única: origens e vendedor de campo ──────────────────────────────────────────
-- As três são SECURITY INVOKER: só a enqueue e o gatilho (DEFINER, donos das tabelas private)
-- chamam. Ficam em private, sem EXECUTE para os papéis da API.
create or replace function private.eva_sale_audit_origins(p_empresa_id uuid)
returns text[]
language plpgsql
stable
security invoker
set search_path = ''
as $fn$
declare
  v_raw jsonb;
  v_list text[];
begin
  select coalesce(override_row.config -> 'audit_origins', default_row.config -> 'audit_origins') into v_raw
    from private.eva_feature_flag_defaults default_row
    left join private.eva_feature_flag_overrides override_row
      on override_row.flag_key = default_row.flag_key and override_row.empresa_id = p_empresa_id
   where default_row.flag_key = 'eva.vender_primeiro_contato';
  if v_raw is not null and jsonb_typeof(v_raw) = 'array' then
    -- whatsapp_eva (funil/IA), import e partner_api nunca entram.
    select array_agg(distinct item.value order by item.value) into v_list
      from jsonb_array_elements_text(v_raw) item
     where item.value in ('field_sale', 'seller_portal', 'manual', 'other');
  end if;
  if v_list is null or cardinality(v_list) = 0 then
    return array['field_sale'];
  end if;
  return v_list;
end;
$fn$;
revoke all on function private.eva_sale_audit_origins(uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sale_audit_seller_mode(p_empresa_id uuid, p_lead_id uuid, p_seller_id uuid)
returns text
language sql
stable
security invoker
set search_path = ''
as $fn$
  select profile.work_mode
    from private.eva_sales_seller_profiles profile
   where profile.empresa_id = p_empresa_id and profile.active
     and profile.seller_user_id = coalesce(
       p_seller_id,
       (select lead.assigned_seller_id from public.crm_leads lead
         where lead.id = p_lead_id and lead.empresa_id = p_empresa_id),
       (select prov.seller_id from private.eva_seller_sale_provenance prov
         where prov.lead_id = p_lead_id and prov.empresa_id = p_empresa_id))
$fn$;
revoke all on function private.eva_sale_audit_seller_mode(uuid, uuid, uuid)
  from public, anon, authenticated, service_role;

create or replace function private.eva_sale_audit_applies(
  p_empresa_id uuid, p_lead_id uuid, p_origin text, p_seller_id uuid
)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $fn$
declare
  v_field_sellers text;
begin
  if p_origin is null or p_origin in ('whatsapp_eva', 'import', 'partner_api') then
    return false;
  end if;
  if p_origin = any (private.eva_sale_audit_origins(p_empresa_id)) then
    return true;
  end if;
  if p_origin not in ('seller_portal', 'manual') then
    return false;
  end if;
  select coalesce(override_row.config ->> 'audit_field_sellers', default_row.config ->> 'audit_field_sellers')
    into v_field_sellers
    from private.eva_feature_flag_defaults default_row
    left join private.eva_feature_flag_overrides override_row
      on override_row.flag_key = default_row.flag_key and override_row.empresa_id = p_empresa_id
   where default_row.flag_key = 'eva.vender_primeiro_contato';
  if coalesce(v_field_sellers, 'true') = 'false' then
    return false;
  end if;
  return coalesce(private.eva_sale_audit_seller_mode(p_empresa_id, p_lead_id, p_seller_id) = 'field', false);
end;
$fn$;
revoke all on function private.eva_sale_audit_applies(uuid, uuid, text, uuid)
  from public, anon, authenticated, service_role;

-- ── 3. Enqueue: mesmo corpo de 20261113200000 + regra do PAP ──────────────────────────────
-- SECURITY DEFINER (justificativa): igual a 20261111250000/20261113200000 (proposta, links, auditoria,
-- supressões e conversas ficam em private ou fora da RLS de quem chama). Execute só para service_role.
create or replace function private.eva_sale_audit_enqueue(
  p_empresa_id uuid, p_lead_id uuid, p_proposal_id uuid default null, p_actor_id uuid default null
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
  v_origin text;
  p private.eva_sales_proposals;
  v_digits text;
  v_hash text;
  v_hash_opt text;
  v_variants text[];
  v_publish jsonb;
  v_local timestamp;
  v_scheduled timestamptz;
  v_tz text := 'America/Sao_Paulo';
  v_start time := time '08:00';
  v_end time := time '20:00';
  v_day_start timestamptz;
  v_kind text;
  v_prod_id uuid;
  v_plan_id uuid;
  v_amount bigint;
  v_seller uuid;
  v_code text;
begin
  if p_empresa_id is null or p_lead_id is null then
    return jsonb_build_object('status', 'not_allowed',
      'message', 'Venda não encontrada.', 'scheduledFor', null);
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.vender_primeiro_contato')
     or not private.eva_chips_flag(p_empresa_id, 'eva.whatsapp_transacional')
     or not private.eva_chips_flag(p_empresa_id, 'eva.proposta_profissional') then
    return jsonb_build_object('status', 'disabled',
      'message', 'A confirmação pela Eva ainda não está ligada. Mostre o QR Code para o cliente falar com a Eva.',
      'scheduledFor', null);
  end if;
  -- Proposta de produto (MobiPedidos/FreeMobi): o id vem do gatilho. Atrás das flags
  -- eva.vender_auditoria_produtos e eva.vender_auditoria_sem_link (a mensagem do produto não tem link).
  if p_proposal_id is not null then
    if exists (select 1 from private.eva_product_proposals x
                where x.id = p_proposal_id and x.empresa_id = p_empresa_id) then
      v_kind := 'product_proposal';
    elsif exists (select 1 from private.eva_product_sales x
                   where x.id = p_proposal_id and x.empresa_id = p_empresa_id) then
      v_kind := 'product_sale';
    end if;
  end if;
  if v_kind is not null
     and (not private.eva_chips_flag(p_empresa_id, 'eva.vender_auditoria_produtos')
       or not private.eva_chips_flag(p_empresa_id, 'eva.vender_auditoria_sem_link')) then
    return jsonb_build_object('status', 'disabled',
      'message', 'A confirmação pela Eva da venda de produto ainda não está ligada.',
      'scheduledFor', null);
  end if;
  select * into v_lead from public.crm_leads lead
   where lead.id = p_lead_id and lead.empresa_id = p_empresa_id and lead.lifecycle_status = 'active';
  if not found then
    return jsonb_build_object('status', 'not_allowed',
      'message', 'Venda não encontrada.', 'scheduledFor', null);
  end if;

  perform pg_advisory_xact_lock(hashtextextended('eva_sale_audit:' || v_lead.id::text, 0));

  -- Uma vez por venda.
  if exists (select 1 from private.eva_sale_audits audit where audit.lead_id = v_lead.id) then
    return jsonb_build_object('status', 'already_sent',
      'message', 'A Eva já mandou a confirmação desta venda para o cliente.', 'scheduledFor', null);
  end if;

  -- Venda que nasceu na conversa com a Eva não passa por auditoria.
  v_origin := private.eva_sale_origin(p_empresa_id, v_lead.id);
  if v_origin = 'whatsapp_eva' then
    return jsonb_build_object('status', 'has_conversation',
      'message', 'Esta venda nasceu na conversa com a Eva. A proposta segue pela conversa.',
      'scheduledFor', null);
  end if;

  -- Auditoria só para venda do PAP (decisão do dono, 09/11): origem na lista audit_origins (padrão
  -- só field_sale) ou portal/manual de vendedor de campo (audit_field_sellers). Funil não audita.
  if not private.eva_sale_audit_applies(p_empresa_id, v_lead.id, v_origin, p_actor_id) then
    return jsonb_build_object('status', 'origin_not_audited', 'origin', v_origin,
      'sellerWorkMode', private.eva_sale_audit_seller_mode(p_empresa_id, v_lead.id, p_actor_id),
      'message', 'A confirmação pela Eva vale só para venda de campo.', 'scheduledFor', null);
  end if;

  v_digits := private.eva_phone_br_canonical(v_lead.contact_number);
  v_hash := case when v_digits is not null then private.eva_whatsapp_destination_hash(v_digits) end;
  if v_hash is null then
    return jsonb_build_object('status', 'not_allowed',
      'message', 'O telefone do cliente não é um WhatsApp válido.', 'scheduledFor', null);
  end if;
  v_variants := coalesce(private.eva_whatsapp_destination_variants(v_digits), array[]::text[])
    || array[v_digits];
  v_hash_opt := encode(extensions.digest(private.eva_br_mobile_ninth_digit(v_digits), 'sha256'), 'hex');

  -- Uma vez por número na janela (padrão 7 dias): o mesmo telefone não recebe várias auditorias,
  -- mesmo em leads diferentes. Serializa por empresa (cotas) e por número.
  perform pg_advisory_xact_lock(hashtextextended('eva_sale_audit_empresa:' || p_empresa_id::text, 0));
  if exists (select 1 from private.eva_sale_audits audit
              where audit.empresa_id = p_empresa_id and audit.destination_hash = v_hash
                and audit.created_at > now()
                  - make_interval(days => private.eva_sale_audit_limit(p_empresa_id, 'phone_window_days', 7))) then
    return jsonb_build_object('status', 'already_sent_phone',
      'message', 'A Eva já mandou uma confirmação para este número há pouco tempo.', 'scheduledFor', null);
  end if;

  -- Quem pediu para sair (SAIR, supressão, preferência, lista negra) nunca recebe.
  if exists (select 1 from public.crm_contact_suppressions s
      where s.empresa_id = p_empresa_id and s.active and s.channel in ('all', 'whatsapp')
        and (s.destination_hash in (v_hash, v_hash_opt) or s.lead_id = v_lead.id
          or s.lead_id in (select i.lead_id from public.crm_lead_identities i
              where i.empresa_id = p_empresa_id and i.kind in ('phone', 'phone_br')
                and i.canonical_value = any (v_variants))))
     or exists (select 1 from public.crm_contact_preferences pr
       where pr.empresa_id = p_empresa_id and pr.channel = 'whatsapp' and pr.preference = 'opted_out'
         and (pr.lead_id = v_lead.id or pr.lead_id in (select i.lead_id from public.crm_lead_identities i
              where i.empresa_id = p_empresa_id and i.kind in ('phone', 'phone_br')
                and i.canonical_value = any (v_variants))))
     or exists (select 1 from public.blacklist b
       where b.phone = any (v_variants)
         and (b.user_id in (select m.user_id from public.crm_empresa_members m where m.empresa_id = p_empresa_id)
           or b.device_id in (select a.device_id from public.device_empresa_assignments a
               where a.empresa_id = p_empresa_id and a.released_at is null))) then
    return jsonb_build_object('status', 'opted_out',
      'message', 'Este cliente pediu para não receber mensagens.', 'scheduledFor', null);
  end if;

  -- O cliente já escreveu: a proposta segue pelo fluxo normal, sem exceção.
  if private.eva_whatsapp_destination_validated_internal(p_empresa_id, v_digits) then
    return jsonb_build_object('status', 'has_conversation',
      'message', 'O cliente já conversa com a empresa. Envie a proposta pela conversa.',
      'scheduledFor', null);
  end if;

  -- Cotas contra abuso (por dia de São Paulo; config da flag por empresa): por vendedor, quando há
  -- quem pediu, e por empresa.
  v_day_start := ((now() at time zone 'America/Sao_Paulo')::date)::timestamp at time zone 'America/Sao_Paulo';
  if p_actor_id is not null and (select count(*) from private.eva_sale_audits audit
       where audit.actor_id = p_actor_id and audit.created_at >= v_day_start)
     >= private.eva_sale_audit_limit(p_empresa_id, 'seller_per_day', 50) then
    return jsonb_build_object('status', 'limit_seller_day',
      'message', 'Você chegou ao limite de confirmações de hoje. Amanhã a Eva volta a enviar.',
      'scheduledFor', null);
  end if;
  if (select count(*) from private.eva_sale_audits audit
       where audit.empresa_id = p_empresa_id and audit.created_at >= v_day_start)
     >= private.eva_sale_audit_limit(p_empresa_id, 'company_per_day', 300) then
    return jsonb_build_object('status', 'limit_company_day',
      'message', 'A empresa chegou ao limite de confirmações de hoje. Amanhã a Eva volta a enviar.',
      'scheduledFor', null);
  end if;

  if v_kind is null then
  select * into p from private.eva_sales_proposals proposal
   where proposal.lead_id = v_lead.id and proposal.empresa_id = p_empresa_id
     and proposal.status = 'SENT'
     and (p_proposal_id is null or proposal.id = p_proposal_id)
     and (p_actor_id is null or proposal.seller_user_id = p_actor_id)
     and proposal.valid_until >= private.eva_sales_proposal_today()
   order by proposal.updated_at desc
   limit 1
   for update;
  if not found then
    return jsonb_build_object('status', 'no_open_proposal',
      'message', 'Monte a proposta desta venda para a Eva confirmar com o cliente.', 'scheduledFor', null);
  end if;

  begin
    v_publish := private.eva_sales_proposal_publish(p.id, 'SELLER', p_actor_id, v_lead.conversation_id, 'PENDING');
  exception when sqlstate '22023' or sqlstate '55000' then
    return jsonb_build_object('status', 'no_open_proposal',
      'message', 'A proposta precisa ser revisada antes de a Eva confirmar com o cliente.',
      'scheduledFor', null);
  end;

  insert into private.eva_sale_audits
    (empresa_id, lead_id, proposal_id, link_id, origin, actor_id, destination_hash)
  values (p_empresa_id, v_lead.id, p.id, (v_publish ->> 'linkId')::uuid, v_origin, p_actor_id, v_hash);
  else
    -- Fonte do produto: a proposta (FreeMobi) ou o link de venda (MobiPedidos) deste lead, aberta.
    if v_kind = 'product_proposal' then
      select pp.product_id, pp.product_plan_id, pp.seller_user_id,
             coalesce(pp.monthly_amount_cents, plan.price_cents)
        into v_prod_id, v_plan_id, v_seller, v_amount
        from private.eva_product_proposals pp
        left join public.eva_product_plans plan on plan.id = pp.product_plan_id
       where pp.id = p_proposal_id and pp.empresa_id = p_empresa_id and pp.source_lead_id = v_lead.id
         and pp.status in ('SENT', 'ACCEPTED')
         and (pp.valid_until is null or pp.valid_until >= private.eva_sales_proposal_today())
       for update of pp;
    else
      select ps.product_id, ps.plan_id, ps.seller_user_id, plan.price_cents
        into v_prod_id, v_plan_id, v_seller, v_amount
        from private.eva_product_sales ps
        left join public.eva_product_plans plan on plan.id = ps.plan_id
       where ps.id = p_proposal_id and ps.empresa_id = p_empresa_id and ps.lead_id = v_lead.id
         and ps.status in ('OPEN', 'ACCEPTED')
         and (ps.status = 'ACCEPTED' or ps.valid_until >= private.eva_sales_proposal_today())
       for update of ps;
    end if;
    if v_prod_id is null or (p_actor_id is not null and v_seller is distinct from p_actor_id) then
      return jsonb_build_object('status', 'no_open_proposal',
        'message', 'Monte a proposta desta venda para a Eva confirmar com o cliente.', 'scheduledFor', null);
    end if;
    -- Plano sem mensalidade (grátis) só recebe boas-vindas, não auditoria (onboarding-script.ts).
    if coalesce(v_amount, 0) <= 0 then
      return jsonb_build_object('status', 'not_allowed',
        'message', 'Plano sem mensalidade não passa por confirmação.', 'scheduledFor', null);
    end if;
    select product.code into v_code from public.eva_products product where product.id = v_prod_id;
    insert into private.eva_sale_audits
      (empresa_id, lead_id, origin, actor_id, destination_hash, product_kind, product_source_id,
       product_code, delivery_status)
    values (p_empresa_id, v_lead.id, v_origin, p_actor_id, v_hash, v_kind, p_proposal_id, v_code, 'PENDING');
  end if;

  -- A entrega sai das 8h às 20h (o claim e a faixa conferem); fora disso, no próximo horário.
  select greatest(st.window_start, time '08:00'), least(st.window_end, time '20:00'), st.timezone
    into v_start, v_end, v_tz
    from private.eva_whatsapp_transactional_settings st where st.empresa_id = p_empresa_id;
  if not found then
    v_start := time '08:00'; v_end := time '20:00'; v_tz := 'America/Sao_Paulo';
  end if;
  v_local := now() at time zone v_tz;
  if v_local::time < v_start then
    v_scheduled := (v_local::date + v_start) at time zone v_tz;
  elsif v_local::time >= v_end then
    v_scheduled := ((v_local::date + 1) + v_start) at time zone v_tz;
  end if;

  return jsonb_build_object('status', 'queued',
    'message', case when v_scheduled is null
      then 'A Eva vai mandar agora a confirmação da compra para o cliente.'
      else 'A Eva manda a confirmação da compra no próximo horário permitido.' end,
    'scheduledFor', to_jsonb(v_scheduled));
end;
$$;
revoke all on function private.eva_sale_audit_enqueue(uuid, uuid, uuid, uuid)
  from public, anon, authenticated;
grant execute on function private.eva_sale_audit_enqueue(uuid, uuid, uuid, uuid) to service_role;

-- ── 4. Gatilho: mesmo corpo de 20261113200000 + regra do PAP ──────────────────────────────
-- SECURITY DEFINER (justificativa): igual a 20261113200000 (lê flags, propostas e ledger em private);
-- função de gatilho, sem EXECUTE para nenhum papel da API.
create or replace function private.eva_vender_sale_audit_trigger()
returns trigger
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_row jsonb := to_jsonb(new);
  v_empresa uuid := nullif(v_row ->> 'empresa_id', '')::uuid;
  v_lead uuid := coalesce(nullif(v_row ->> 'lead_id', ''), nullif(v_row ->> 'source_lead_id', ''))::uuid;
  v_id uuid := nullif(v_row ->> 'id', '')::uuid;
  v_table text := tg_argv[0];
  v_actor uuid := coalesce(nullif(v_row ->> 'seller_user_id', ''), nullif(v_row ->> 'seller_id', ''))::uuid;
  v_mode text;
  v_old_status text;
  v_origin text;
  v_proposal uuid;
  v_open integer;
  v_status text;
begin
  if v_empresa is null or v_lead is null
     or not private.eva_chips_flag(v_empresa, 'eva.vender_agente_onboarding') then
    return new;
  end if;
  select p.audit_trigger into v_mode from private.eva_vender_onboarding_params(v_empresa) p;
  -- Só a venda que acabou de nascer/mudar: venda manual ao inserir; proposta na virada de status.
  if v_table = 'crm_manual_sales' then
    if tg_op <> 'INSERT' then return new; end if;
  else
    v_status := v_row ->> 'status';
    v_old_status := case when tg_op = 'UPDATE' then to_jsonb(old) ->> 'status' end;
    -- Link de venda do MobiPedidos (eva_product_sales): OPEN é o "enviado" das outras propostas.
    if v_table = 'eva_product_sales' then
      v_status := case when v_status = 'OPEN' then 'SENT' else v_status end;
      v_old_status := case when v_old_status = 'OPEN' then 'SENT' else v_old_status end;
    end if;
    if v_mode = 'on_sale_created' then
      if v_status not in ('ACCEPTED', 'CONFIRMED')
         or v_old_status in ('ACCEPTED', 'CONFIRMED') then
        return new;
      end if;
    elsif v_status is distinct from 'SENT' or v_old_status = 'SENT' then
      return new;
    end if;
  end if;
  if to_regprocedure('private.eva_sale_origin(uuid,uuid)') is null
     or to_regprocedure('private.eva_sale_audit_enqueue(uuid,uuid,uuid,uuid)') is null then
    raise warning 'eva_vender_sale_audit: funções da E3 ausentes, venda % sem auditoria', v_id;
    return new;
  end if;
  begin
    v_origin := private.eva_sale_origin(v_empresa, v_lead);
    if v_origin is not distinct from 'whatsapp_eva' then
      return new;
    end if;

    -- Auditoria só para venda do PAP (decisão do dono, 09/11): fora da regra, registra e não enfileira.
    if not private.eva_sale_audit_applies(v_empresa, v_lead, v_origin, v_actor) then
      if not exists (select 1 from public.eva_event_ledger e
          where e.empresa_id = v_empresa and e.aggregate_id = v_id
            and e.event_type = 'sale_audit.skipped_origin') then
        insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
        values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_origin',
          jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin,
            'sellerWorkMode', private.eva_sale_audit_seller_mode(v_empresa, v_lead, v_actor)));
      end if;
      return new;
    end if;

    if v_table in ('eva_product_proposals', 'eva_product_sales') then
      -- Flag eva.vender_auditoria_produtos desligada: como antes (a proposta de produto só registra o
      -- evento; o link de venda do MobiPedidos não faz nada).
      if not private.eva_chips_flag(v_empresa, 'eva.vender_auditoria_produtos') then
        if v_table = 'eva_product_proposals' and not exists (select 1 from public.eva_event_ledger e
            where e.empresa_id = v_empresa and e.aggregate_id = v_id
              and e.event_type = 'sale_audit.skipped_unsupported_product') then
          insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
          values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_unsupported_product',
            jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin));
        end if;
        return new;
      end if;
      -- A mensagem do produto não tem link: precisa da flag eva.vender_auditoria_sem_link.
      if not private.eva_chips_flag(v_empresa, 'eva.vender_auditoria_sem_link') then
        if not exists (select 1 from public.eva_event_ledger e
            where e.empresa_id = v_empresa and e.aggregate_id = v_id
              and e.event_type = 'sale_audit.skipped_no_link_channel') then
          insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
          values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_no_link_channel',
            jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin));
        end if;
        return new;
      end if;
      -- A fonte exata é o id da proposta/venda que disparou; a enqueue recusa o que não bate.
      perform private.eva_sale_audit_enqueue(v_empresa, v_lead, v_id, v_actor);
      return new;
    end if;

    if v_table = 'eva_sales_proposals' then
      v_proposal := v_id;
    else
      select count(*), (array_agg(sp.id))[1] into v_open, v_proposal
        from private.eva_sales_proposals sp
       where sp.empresa_id = v_empresa and sp.lead_id = v_lead
         and sp.status in ('SENT', 'ACCEPTED', 'CONFIRMED');
      if v_open <> 1 then
        v_proposal := null;
      end if;
    end if;
    -- A proposta exata precisa existir com o lead certo; senão recusa sem enfileirar.
    if v_proposal is null or not exists (
        select 1 from private.eva_sales_proposals sp
         where sp.id = v_proposal and sp.empresa_id = v_empresa and sp.lead_id = v_lead) then
      if not exists (select 1 from public.eva_event_ledger e
          where e.empresa_id = v_empresa and e.aggregate_id = v_id
            and e.event_type = 'sale_audit.skipped_no_exact_proposal') then
        insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload)
        values (v_empresa, 'sale_audit', v_id, 'sale_audit.skipped_no_exact_proposal',
          jsonb_build_object('leadId', v_lead, 'table', v_table, 'origin', v_origin));
      end if;
      return new;
    end if;
    perform private.eva_sale_audit_enqueue(v_empresa, v_lead, v_proposal, v_actor);
  exception when others then
    raise warning 'eva_vender_sale_audit: falha ao enfileirar venda %: %', v_id, sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.eva_vender_sale_audit_trigger()
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
