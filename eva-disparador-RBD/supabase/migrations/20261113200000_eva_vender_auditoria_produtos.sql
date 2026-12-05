-- Eva Vende V1.1, frente C: auditoria de venda também para MobiPedidos e FreeMobi, e mensagem sem link.
--
-- Hoje a venda de produto (MobiPedidos/FreeMobi) não passa pela confirmação da Eva: o gatilho
-- private.eva_vender_sale_audit_trigger registra sale_audit.skipped_unsupported_product. Esta migration
-- faz a auditoria valer para eles, atrás da flag eva.vender_auditoria_produtos (desligada).
--
-- O que muda (tudo aditivo; flags desligadas = comportamento de hoje):
--   1. Flags eva.vender_auditoria_produtos e eva.vender_auditoria_sem_link, ambas OFF.
--   2. private.eva_sale_audits (20261111250000) ganha a fonte de produto: proposal_id e link_id passam
--      a aceitar nulo quando a auditoria é de produto (product_kind, product_source_id, product_code e
--      a entrega no próprio registro). Cota por vendedor/empresa, janela de telefone, uma vez por
--      venda e o agente J (que lê esta tabela) valem igual para produto.
--   3. private.eva_sale_audit_enqueue: mesmo corpo da main (20261111250000) + o ramo de produto, escolhido
--      pelo id (p_proposal_id é de eva_product_proposals ou de eva_product_sales). Mesmas barreiras.
--   4. private.eva_product_audit_text: mensagem do produto certo (nome, plano, valor, vendedor), sem link.
--   5. private.eva_sale_audit_match (exceção E3, só a barreira 5, uma vez por venda): ramo de produto.
--      private.eva_whatsapp_transactional_decide NÃO muda (já chama o match para flow_crm/auditoria_venda).
--   6. private.eva_sales_proposal_deliveries_claim_at e public.eva_sales_proposal_delivery_mark: a
--      entrega da auditoria de produto sai pelo mesmo caminho do worker eva-whatsapp-avisos.
--   7. private.eva_sale_audit_text: com a flag eva.vender_auditoria_sem_link a auditoria da MobiMedical
--      também sai sem {{link}} (responder SIM). O worker só aceita texto sem {{link}} quando a entrega
--      traz reason = auditoria_venda.
--   8. private.eva_vender_sale_audit_trigger: ramo de produto + gatilho em private.eva_product_sales
--      (o link de venda do MobiPedidos: a proposta genérica é bloqueada para ele, 20261110210100).
--
-- Plano sem mensalidade (grátis) não leva auditoria (só boas-vindas), como em onboarding-script.ts.
-- Não toca provedor, segredo, Edge Function, pg_cron nem runtime env. Nenhum dado existente muda.
-- Rollback: forward-fix (flags desligadas fecham tudo).

begin;

-- ── 1. Flags (desligadas) ────────────────────────────────────────────────────────────────
-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.vender_auditoria_produtos',
  false,
  jsonb_build_object(
    'description', 'Eva Vende: a Eva também confirma pelo WhatsApp a venda de MobiPedidos e FreeMobi.',
    'release', 'eva_trem_vender_v11_20261113'
  )
)
on conflict (flag_key) do nothing;

-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.vender_auditoria_sem_link',
  false,
  jsonb_build_object(
    'description', 'Eva Vende: mensagem de auditoria sem link (o cliente responde SIM).',
    'release', 'eva_trem_vender_v11_20261113'
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Auditoria de produto na mesma tabela ──────────────────────────────────────────────
alter table private.eva_sale_audits alter column proposal_id drop not null;
alter table private.eva_sale_audits alter column link_id drop not null;
alter table private.eva_sale_audits
  add column if not exists product_kind text,
  add column if not exists product_source_id uuid,
  add column if not exists product_code text,
  add column if not exists delivery_status text,
  add column if not exists delivery_code text,
  add column if not exists delivery_attempts integer not null default 0,
  add column if not exists delivery_retry_at timestamptz;
alter table private.eva_sale_audits drop constraint if exists eva_sale_audits_product_kind_check;
alter table private.eva_sale_audits add constraint eva_sale_audits_product_kind_check
  check (product_kind is null or product_kind in ('product_proposal', 'product_sale'));
alter table private.eva_sale_audits drop constraint if exists eva_sale_audits_delivery_status_check;
alter table private.eva_sale_audits add constraint eva_sale_audits_delivery_status_check
  check (delivery_status is null
    or delivery_status in ('PENDING', 'CLAIMED', 'SENT', 'DEFERRED', 'REFUSED', 'FAILED'));
alter table private.eva_sale_audits drop constraint if exists eva_sale_audits_source_check;
alter table private.eva_sale_audits add constraint eva_sale_audits_source_check
  check ((proposal_id is not null and link_id is not null and product_source_id is null
          and product_kind is null and delivery_status is null)
      or (proposal_id is null and link_id is null and product_source_id is not null
          and product_kind is not null and delivery_status is not null));
create unique index if not exists eva_sale_audits_product_source_uidx
  on private.eva_sale_audits (product_source_id) where product_source_id is not null;
create index if not exists eva_sale_audits_product_delivery_idx
  on private.eva_sale_audits (delivery_status, delivery_retry_at)
  where product_source_id is not null and delivery_status in ('PENDING', 'DEFERRED');

-- ── 3. Texto da auditoria de produto (sem link) ──────────────────────────────────────────
-- Mesmas variáveis do auditMessage (onboarding-script.ts): primeiro nome, produto, vendedor, plano,
-- valor mensal e a origem. A forma de pagamento só entra quando o produto a define (MobiPedidos:
-- PIX recorrente). Termina com SIM / NÃO RECONHEÇO / SAIR.
-- SECURITY DEFINER (justificativa): lê lead, perfil do vendedor, proposta/venda de produto (private)
-- e catálogo; fica em private, sem GRANT.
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
  select initcap(nullif(split_part(btrim(coalesce(lead.contact_name, '')), ' ', 1), '')) into v_first
    from public.crm_leads lead where lead.id = a.lead_id;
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
  select nullif(split_part(btrim(coalesce(profile.name, '')), ' ', 1), '') into v_seller
    from public.profiles profile where profile.id = coalesce(v_seller_id, a.actor_id);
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

-- ── 4. Texto da auditoria da MobiMedical: variante sem link (flag eva.vender_auditoria_sem_link) ──
-- Mesmo corpo de 20261111250000; só acrescenta a variante sem link.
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
  select initcap(nullif(split_part(btrim(coalesce(lead.contact_name, '')), ' ', 1), '')) into v_first
    from public.crm_leads lead where lead.id = p.lead_id;
  select nullif(split_part(btrim(coalesce(profile.name, '')), ' ', 1), '') into v_seller
    from public.profiles profile where profile.id = p.seller_user_id;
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

-- ── 5. Exceção E3 da barreira 5: ramo de produto (mesmo corpo de 20261111250000 + union) ──
create or replace function private.eva_sale_audit_match(
  p_empresa_id uuid, p_destination_hash text, p_outbox_id uuid
)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  (select confirmation.id
    from private.eva_sale_audits confirmation
    join private.eva_sales_proposal_links link
      on link.id = confirmation.link_id and link.empresa_id = confirmation.empresa_id
    join private.eva_sales_proposals proposal
      on proposal.id = confirmation.proposal_id and proposal.lead_id = confirmation.lead_id
   where p_empresa_id is not null and p_destination_hash is not null
     and confirmation.product_source_id is null
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_primeiro_contato')
     and confirmation.empresa_id = p_empresa_id
     and confirmation.destination_hash = p_destination_hash
     and link.revoked_at is null and link.channel = 'SELLER'
     and proposal.status = 'SENT'
     and confirmation.origin <> 'whatsapp_eva'
     and (
       (p_outbox_id is null and confirmation.status = 'pending' and link.delivery_status = 'CLAIMED')
       or (p_outbox_id is not null
         and ((confirmation.status = 'pending' and link.delivery_status = 'CLAIMED')
           or (confirmation.status = 'reserved' and confirmation.outbox_id = p_outbox_id))
         and exists (
           select 1 from public.message_delivery_outbox outbox
            where outbox.id = p_outbox_id
              and outbox.idempotency_key like 'proposta:' || link.id::text || ':%')))
   order by confirmation.created_at desc
   limit 1)
  union all
  -- Auditoria de produto (MobiPedidos/FreeMobi; flags eva.vender_auditoria_produtos e
  -- eva.vender_auditoria_sem_link): sem link de proposta. A entrega é a própria linha (CLAIMED) e o
  -- outbox da reserva leva idempotency_key proposta:<id da auditoria>:<tentativa>.
  (select confirmation.id
    from private.eva_sale_audits confirmation
   where p_empresa_id is not null and p_destination_hash is not null
     and confirmation.product_source_id is not null
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_primeiro_contato')
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_auditoria_produtos')
     and private.eva_chips_flag(p_empresa_id, 'eva.vender_auditoria_sem_link')
     and confirmation.empresa_id = p_empresa_id
     and confirmation.destination_hash = p_destination_hash
     and confirmation.origin <> 'whatsapp_eva'
     and (
       (p_outbox_id is null and confirmation.status = 'pending' and confirmation.delivery_status = 'CLAIMED')
       or (p_outbox_id is not null
         and ((confirmation.status = 'pending' and confirmation.delivery_status = 'CLAIMED')
           or (confirmation.status = 'reserved' and confirmation.outbox_id = p_outbox_id))
         and exists (
           select 1 from public.message_delivery_outbox outbox
            where outbox.id = p_outbox_id
              and outbox.idempotency_key like 'proposta:' || confirmation.id::text || ':%')))
   order by confirmation.created_at desc
   limit 1)
  limit 1;
$$;
revoke all on function private.eva_sale_audit_match(uuid, text, uuid)
  from public, anon, authenticated, service_role;

-- ── 6. Caminho interno da auditoria: mesmo corpo de 20261111250000 + ramo de produto ──
-- p_proposal_id passa a poder ser o id de eva_product_proposals ou de eva_product_sales.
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

-- ── 7. Entrega: claim e mark ──
-- Claim: mesmo corpo de 20261111250000 + reason nas entregas de auditoria + auditorias de produto.
create or replace function private.eva_sales_proposal_deliveries_claim_at(p_limit integer, p_at timestamptz)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
  v_prod jsonb := '[]'::jsonb;
  v_left integer;
begin
  if (p_at at time zone 'America/Sao_Paulo')::time < time '08:00'
     or (p_at at time zone 'America/Sao_Paulo')::time >= time '20:00' then
    return '[]'::jsonb;
  end if;
  with candidates as (
    select l.id
      from private.eva_sales_proposal_links l
      join private.eva_sales_proposals p on p.id = l.proposal_id
     where l.channel = 'SELLER' and l.revoked_at is null
       and (l.delivery_status = 'PENDING'
         or (l.delivery_status = 'DEFERRED' and l.delivery_retry_at <= p_at and l.delivery_attempts < 20))
       and private.eva_sales_proposal_link_state(l, p) = 'OPEN'
       and l.created_at > p_at - interval '48 hours'
       and private.eva_chips_flag(l.empresa_id, 'eva.proposta_profissional')
       and private.eva_chips_flag(l.empresa_id, 'eva.whatsapp_transacional')
     order by l.created_at
     limit greatest(1, least(coalesce(p_limit, 20), 100))
     for update of l skip locked
  ), claimed as (
    update private.eva_sales_proposal_links l
       set delivery_status = 'CLAIMED', delivery_attempts = l.delivery_attempts + 1, delivery_retry_at = null
      from candidates c
     where l.id = c.id
    returning l.*
  )
  select coalesce(jsonb_agg(jsonb_build_object(
      'linkId', claimed.id, 'empresaId', claimed.empresa_id, 'leadId', proposal.lead_id,
      'attempt', claimed.delivery_attempts, 'destino', lead.contact_number,
      'conversationId', claimed.conversation_id, 'path', '/proposta/' || claimed.token,
      'messageTemplate', case when confirmation.id is not null
        then private.eva_sale_audit_text(proposal, confirmation.origin)
        else private.eva_sales_proposal_whatsapp_text(private.eva_sales_proposal_content(proposal)) end
    ) || case when confirmation.id is not null
        then jsonb_build_object('reason', 'auditoria_venda') else '{}'::jsonb end), '[]'::jsonb)
    into v_rows
    from claimed
    join private.eva_sales_proposals proposal on proposal.id = claimed.proposal_id
    left join public.crm_leads lead on lead.id = proposal.lead_id
    left join private.eva_sale_audits confirmation
      on confirmation.link_id = claimed.id and confirmation.status = 'pending'
     and private.eva_chips_flag(claimed.empresa_id, 'eva.vender_primeiro_contato');
  -- Auditoria de produto (MobiPedidos/FreeMobi): sem link de proposta; o id da entrega é o da
  -- própria auditoria e o texto vem de private.eva_product_audit_text. Só com as duas flags.
  v_left := greatest(1, least(coalesce(p_limit, 20), 100)) - jsonb_array_length(v_rows);
  if v_left > 0 then
    with candidates as (
      select a.id
        from private.eva_sale_audits a
       where a.product_source_id is not null
         and a.status = 'pending'
         and (a.delivery_status = 'PENDING'
           or (a.delivery_status = 'DEFERRED' and a.delivery_retry_at <= p_at and a.delivery_attempts < 20))
         and a.created_at > p_at - interval '48 hours'
         and (exists (select 1 from private.eva_product_proposals pp
                       where pp.id = a.product_source_id and pp.status in ('SENT', 'ACCEPTED'))
           or exists (select 1 from private.eva_product_sales ps
                       where ps.id = a.product_source_id and ps.status in ('OPEN', 'ACCEPTED')))
         and private.eva_chips_flag(a.empresa_id, 'eva.whatsapp_transacional')
         and private.eva_chips_flag(a.empresa_id, 'eva.vender_primeiro_contato')
         and private.eva_chips_flag(a.empresa_id, 'eva.vender_auditoria_produtos')
         and private.eva_chips_flag(a.empresa_id, 'eva.vender_auditoria_sem_link')
       order by a.created_at
       limit v_left
       for update of a skip locked
    ), claimed as (
      update private.eva_sale_audits a
         set delivery_status = 'CLAIMED', delivery_attempts = a.delivery_attempts + 1, delivery_retry_at = null
        from candidates c
       where a.id = c.id
      returning a.*
    )
    select coalesce(jsonb_agg(jsonb_build_object(
        'linkId', claimed.id, 'empresaId', claimed.empresa_id, 'leadId', claimed.lead_id,
        'attempt', claimed.delivery_attempts, 'destino', lead.contact_number,
        'conversationId', null, 'path', null, 'reason', 'auditoria_venda',
        'messageTemplate', private.eva_product_audit_text(claimed.id)
      )), '[]'::jsonb)
      into v_prod
      from claimed
      left join public.crm_leads lead on lead.id = claimed.lead_id;
  end if;
  return v_rows || v_prod;
end;
$$;
revoke all on function private.eva_sales_proposal_deliveries_claim_at(integer, timestamptz)
  from public, anon, authenticated, service_role;

-- Mark: mesmo corpo de 20261031241400 + auditoria de produto (id da entrega = id da auditoria).
create or replace function public.eva_sales_proposal_delivery_mark(p_link_id uuid, p_status text, p_code text default null)
returns boolean
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if auth.role() is distinct from 'service_role' then
    raise exception 'whatsapp_transactional_denied' using errcode = '42501';
  end if;
  if p_status not in ('SENT', 'DEFERRED', 'REFUSED', 'FAILED') then
    raise exception 'invalid proposal delivery status' using errcode = '22023';
  end if;
  update private.eva_sales_proposal_links
     set delivery_status = p_status, delivery_code = left(p_code, 120),
         delivery_retry_at = case when p_status = 'DEFERRED' then now() + interval '30 minutes' end
   where id = p_link_id and delivery_status = 'CLAIMED';
  if found then return true; end if;
  -- Auditoria de produto (sem link): o id da entrega é o da própria auditoria.
  update private.eva_sale_audits
     set delivery_status = p_status, delivery_code = left(p_code, 120),
         delivery_retry_at = case when p_status = 'DEFERRED' then now() + interval '30 minutes' end
   where id = p_link_id and product_source_id is not null and delivery_status = 'CLAIMED';
  return found;
end;
$$;
revoke all on function public.eva_sales_proposal_delivery_mark(uuid, text, text) from public, anon, authenticated, service_role;
grant execute on function public.eva_sales_proposal_delivery_mark(uuid, text, text) to service_role;

-- ── 8. Gatilho: ramo de produto e gatilho do link de venda do MobiPedidos ──
-- Mesmo corpo de 20261111300000; sem a flag eva.vender_auditoria_produtos tudo fica como antes.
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


drop trigger if exists eva_vender_sale_audit_product_sales on private.eva_product_sales;
create trigger eva_vender_sale_audit_product_sales
  after insert or update of status on private.eva_product_sales
  for each row execute function private.eva_vender_sale_audit_trigger('eva_product_sales');

notify pgrst, 'reload schema';
commit;
