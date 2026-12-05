-- eva_vender_primeiro_contato_20261111 (Trem V1 "Eva Vende", frente E3): confirmação da venda
-- pela Eva no WhatsApp (UzAPI, número não oficial), assim que o vendedor sobe a venda no portal.
--
-- Decisão do dono (08/11, final): "como já fazemos hoje, o cliente vai só confirmar a compra que
-- acabou de fazer, como se fosse uma equipe de auditoria de vendas; a mensagem chega assim que o
-- vendedor sobe a venda". Não é prospecção: é o envio da proposta que já existe
-- (eva_sales_proposal_send / private.eva_sales_proposal_publish, link /proposta/:token com aceite
-- por CPF + código), entregue pelo worker eva-whatsapp-avisos (eva_sales_proposal_deliveries_claim
-- e _delivery_mark) pela faixa transacional (20261031235500; núcleo atual em 20261031241700).
--
-- O que é novo (aditivo, atrás de flag desligada; nenhuma Edge Function muda):
--   1. Flag eva.vender_primeiro_contato (OFF). Cotas contra abuso no config (por empresa na
--      override): seller_per_day 50, company_per_day 300 e phone_window_days 7 (o mesmo número
--      não recebe outra auditoria dentro da janela).
--   2. Motivo auditoria_venda na lista fechada da faixa (núcleo e registro).
--   3. private.eva_sale_origin(empresa, lead): origem padronizada (SALE_ORIGINS do contrato),
--      derivada dos dados que já existem. A auditoria vale para toda origem <> whatsapp_eva
--      (ampliação do dono: "sempre que a venda não vier pelo próprio WhatsApp, como por exemplo API").
--   4. private.eva_sale_audit_enqueue(empresa, lead, proposta, ator): caminho interno (service_role
--      e a RPC abaixo; a frente J usa nas outras origens). Publica o link da proposta aberta para
--      entrega pelo worker e devolve exatamente firstContactResultSchema; uma vez por venda.
--      public.eva_vendedor_primeiro_contato_enfileirar(p_empresa_id, p_lead_id) é a porta do portal.
--   5. Exceção que dispensa SÓ a barreira 5 ("o número já escreveu") para essa entrega. O worker
--      entrega a proposta com o motivo flow_crm (fixo na Edge, que não muda); o núcleo reconhece a
--      confirmação pelo número, pelo link em entrega e, na reserva, pelo outbox da própria entrega
--      (idempotency_key proposta:<link>:<tentativa>), e registra o envio com o motivo
--      auditoria_venda. As barreiras 1-4 e 6-9 continuam valendo sem exceção
--      (flag da faixa, efeito externo, opt-out/supressão/blacklist, modo de teste, 8h-20h,
--      limites por contato e por chip, grupo de chips).
--   6. O texto da entrega vem do banco: o claim devolve a mensagem de confirmação
--      (firstContactPreview em src/lib/eva/vender/contract.ts) no lugar do resumo da proposta.
--
-- Como o lead do vendedor é reconhecido (origem seller_portal e porta do portal): o gatilho
-- de auditoria que já existe
-- (private.audit_crm_lead_change, 20260731073940) grava em public.crm_lead_audit_events a linha
-- action = 'lead_created' com actor_user_id = auth.uid() e metadata.assigned_seller_id. O
-- eva_vendedor_venda_criar é SECURITY INVOKER, então o lead que o vendedor criou no portal tem
-- autor = dono = o vendedor. Lead importado, da fila, da IA ou criado por outra pessoa não passa.
-- routing_source precisa ser nulo (balcão) ou 'field_sale' (Campo).
--
-- A resposta do cliente: o inbound (supabase/functions/_shared/inbound.ts) trata SAIR antes de
-- tudo (persistInboundOptout) e materializa o lead pela identidade de telefone
-- (public.ensure_crm_lead_for_ai), religando a conversa ao lead que já tem assigned_seller_id
-- (routing_status = 'assigned'). Nada disso muda aqui.
--
-- Não toca provedor, segredo, Edge Function, pg_cron nem runtime env. Nenhum dado existente muda.

begin;

-- ── 1. Flag (desligada) ──────────────────────────────────────────────────────────────────
-- dono: Ederson
insert into private.eva_feature_flag_defaults (flag_key, enabled, config)
values (
  'eva.vender_primeiro_contato',
  false,
  jsonb_build_object(
    'description', 'Eva Vende: a Eva confirma pelo WhatsApp a venda que o vendedor subiu no portal.',
    'release', 'eva_trem_vender_v1_20261111',
    'seller_per_day', 50,
    'company_per_day', 300,
    'phone_window_days', 7
  )
)
on conflict (flag_key) do nothing;

-- ── 2. Auditoria da venda (uma por venda: por lead e por proposta) ───────────────────────
-- origin: a origem padronizada (SALE_ORIGINS do contrato) derivada por private.eva_sale_origin;
-- whatsapp_eva nunca entra aqui. actor_id: quem pediu (vendedor no portal) ou nulo (service_role).
create table if not exists private.eva_sale_audits (
  id uuid primary key default gen_random_uuid(),
  empresa_id uuid not null references public.crm_empresas(id) on delete cascade,
  lead_id uuid not null unique references public.crm_leads(id) on delete cascade,
  proposal_id uuid not null unique references private.eva_sales_proposals(id) on delete cascade,
  link_id uuid not null unique references private.eva_sales_proposal_links(id) on delete cascade,
  origin text not null check (origin in
    ('seller_portal', 'field_sale', 'partner_api', 'manual', 'import', 'other')),
  actor_id uuid,
  destination_hash text not null check (destination_hash ~ '^[0-9a-f]{64}$'),
  status text not null default 'pending' check (status in ('pending', 'reserved')),
  outbox_id uuid,
  reserved_at timestamptz,
  created_at timestamptz not null default now(),
  check ((status = 'reserved') = (outbox_id is not null))
);
create index if not exists eva_sale_audits_phone_idx
  on private.eva_sale_audits (empresa_id, destination_hash, created_at);
create index if not exists eva_sale_audits_actor_idx
  on private.eva_sale_audits (actor_id, created_at) where actor_id is not null;
create index if not exists eva_sale_audits_empresa_day_idx
  on private.eva_sale_audits (empresa_id, created_at);
create index if not exists eva_sale_audits_destination_idx
  on private.eva_sale_audits (empresa_id, destination_hash)
  where status = 'pending';
comment on table private.eva_sale_audits is
  'Auditoria de venda: confirmação pela Eva da venda que não nasceu no WhatsApp (uma por venda). Só o hash do número.';
alter table private.eva_sale_audits enable row level security;
drop policy if exists eva_sale_audits_deny on private.eva_sale_audits;
create policy eva_sale_audits_deny on private.eva_sale_audits using (false);
revoke all on private.eva_sale_audits from public, anon, authenticated, service_role;

-- Cota da flag: a config da override da empresa vale sobre a do padrão; valor inválido cai no
-- padrão do código. SECURITY DEFINER (justificativa): lê as tabelas private de flag; fica em
-- private, sem GRANT.
create or replace function private.eva_sale_audit_limit(p_empresa_id uuid, p_key text, p_fallback integer)
returns integer
language plpgsql
stable
security definer
set search_path = ''
as $fn$
declare
  v_raw text;
begin
  select coalesce(override_row.config ->> p_key, default_row.config ->> p_key) into v_raw
    from private.eva_feature_flag_defaults default_row
    left join private.eva_feature_flag_overrides override_row
      on override_row.flag_key = default_row.flag_key and override_row.empresa_id = p_empresa_id
   where default_row.flag_key = 'eva.vender_primeiro_contato';
  if v_raw is null or v_raw !~ '^[0-9]{1,5}$' then return p_fallback; end if;
  return v_raw::integer;
end;
$fn$;
revoke all on function private.eva_sale_audit_limit(uuid, text, integer)
  from public, anon, authenticated, service_role;

-- ── 3. Motivo novo no registro da faixa (lista fechada) ──────────────────────────────────
do $$
declare
  v_name text;
begin
  for v_name in
    select con.conname from pg_constraint con
     where con.conrelid = 'private.eva_whatsapp_transactional_log'::regclass
       and con.contype = 'c'
       and pg_get_constraintdef(con.oid) ilike '%aviso_vendedor%'
  loop
    execute format('alter table private.eva_whatsapp_transactional_log drop constraint %I', v_name);
  end loop;
end;
$$;
alter table private.eva_whatsapp_transactional_log
  add constraint eva_whatsapp_transactional_log_reason_check check (reason in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor',
    'pedido_mobipedidos', 'auditoria_venda'));

-- ── 4. Lead criado pelo próprio vendedor no portal ───────────────────────────────────────
-- Prova: a linha lead_created do gatilho de auditoria com o vendedor como autor E como dono na
-- criação, e o vendedor ainda dono hoje. Origem só balcão (nula) ou Campo (field_sale).
-- SECURITY DEFINER (justificativa): lê crm_leads e crm_lead_audit_events sem depender da RLS de
-- quem chama; fica em private, sem GRANT.
create or replace function private.eva_vender_lead_created_by_seller(
  p_lead_id uuid, p_seller_id uuid
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_lead_id is not null and p_seller_id is not null and exists (
    select 1 from public.crm_leads lead
     where lead.id = p_lead_id
       and lead.assigned_seller_id = p_seller_id
       and lead.lifecycle_status = 'active'
       and (lead.routing_source is null or lead.routing_source = 'field_sale')
       and exists (
         select 1 from public.crm_lead_audit_events audit
          where audit.lead_id = lead.id and audit.empresa_id = lead.empresa_id
            and audit.action = 'lead_created'
            and audit.actor_user_id = p_seller_id
            and audit.metadata ->> 'assigned_seller_id' = p_seller_id::text));
$$;
revoke all on function private.eva_vender_lead_created_by_seller(uuid, uuid)
  from public, anon, authenticated, service_role;

-- ── 5. A confirmação que abre a exceção da barreira 5 (só o núcleo da faixa consulta) ────
-- Sem outbox (consulta antes do envio): confirmação em aberto deste número com o link da proposta
-- em entrega (CLAIMED). Com outbox (reserva logo antes de sair): além disso, o outbox precisa ser o
-- da própria entrega da proposta (idempotency_key proposta:<link>:<tentativa>); a mesma reserva
-- repetida (mesmo outbox) continua valendo. Reservada uma vez, nunca abre de novo.
-- SECURITY DEFINER (justificativa): lê a confirmação, o link e a proposta (private) e o outbox;
-- fica em private, sem GRANT.
create or replace function private.eva_sale_audit_match(
  p_empresa_id uuid, p_destination_hash text, p_outbox_id uuid
)
returns uuid
language sql
stable
security definer
set search_path = ''
as $$
  select confirmation.id
    from private.eva_sale_audits confirmation
    join private.eva_sales_proposal_links link
      on link.id = confirmation.link_id and link.empresa_id = confirmation.empresa_id
    join private.eva_sales_proposals proposal
      on proposal.id = confirmation.proposal_id and proposal.lead_id = confirmation.lead_id
   where p_empresa_id is not null and p_destination_hash is not null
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
   limit 1;
$$;
revoke all on function private.eva_sale_audit_match(uuid, text, uuid)
  from public, anon, authenticated, service_role;

-- ── 6. Núcleo da faixa: mesmo corpo de 20261031241700, com o motivo e a exceção acima ────
create or replace function private.eva_whatsapp_transactional_decide(
  p_device_id uuid,
  p_destination text,
  p_reason text,
  p_origin text,
  p_outbox_id uuid,
  p_at timestamptz
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_empresa uuid;
  s private.eva_whatsapp_transactional_settings;
  v_digits text := regexp_replace(coalesce(p_destination, ''), '\D', '', 'g');
  v_canonical text;
  v_hash text;
  v_hash_optout text;
  v_variants text[];
  v_local timestamp;
  v_day_start timestamptz;
  v_count integer;
  v_internal boolean;
  v_phone_change boolean := false;
  v_confirmation uuid;
  v_send_product text;
  v_pedido boolean := p_reason = 'pedido_mobipedidos';
  v_limit integer;
begin
  if p_device_id is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;
  select assignment.empresa_id into v_empresa
    from public.device_empresa_assignments assignment
   where assignment.device_id = p_device_id and assignment.released_at is null
   order by assignment.assigned_at desc nulls last
   limit 1;
  if v_empresa is null then
    return jsonb_build_object('allowed', false, 'code', 'assignment_missing');
  end if;

  -- 1. Flag desligada = recusa, como hoje.
  if not private.eva_chips_flag(v_empresa, 'eva.whatsapp_transacional') then
    return jsonb_build_object('allowed', false, 'code', 'transactional_disabled');
  end if;
  -- 2. O portão do efeito externo continua valendo.
  if private.eva_external_effect_allowed_internal('whatsapp', v_empresa) is distinct from true then
    return jsonb_build_object('allowed', false, 'code', 'external_effect_disabled');
  end if;
  -- 3. Lista fechada de motivos e origens.
  if p_reason is null or p_reason not in (
    'sistema', 'cobranca', 'lembrete_consulta', 'troca_numero', 'carrinho', 'pos_degustacao',
    'aviso_pagamento', 'boas_vindas', 'pix_novo', 'flow_crm', 'aviso_vendedor',
    'pedido_mobipedidos', 'auditoria_venda') then
    return jsonb_build_object('allowed', false, 'code', 'reason_not_allowed');
  end if;
  if p_origin is null or p_origin not in ('flow', 'regua', 'sistema') then
    return jsonb_build_object('allowed', false, 'code', 'origin_not_allowed');
  end if;
  v_internal := p_reason in ('aviso_vendedor', 'sistema');
  if v_internal and not private.eva_chips_flag(v_empresa, 'eva.whatsapp_avisos_internos') then
    return jsonb_build_object('allowed', false, 'code', 'internal_disabled');
  end if;

  -- MobiPedidos: o motivo só vale em chip de loja (conexão em pedidos.whatsapp_connections).
  if v_pedido and not exists (
    select 1 from pedidos.whatsapp_connections w where w.device_id = p_device_id
  ) then
    return jsonb_build_object('allowed', false, 'code', 'pedido_device_not_store');
  end if;

  if char_length(v_digits) < 10 or char_length(v_digits) > 15 then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  v_canonical := private.eva_canonical_whatsapp_destination(v_digits);
  v_hash := private.eva_whatsapp_destination_hash(v_digits);
  if v_hash is null or v_canonical is null then
    return jsonb_build_object('allowed', false, 'code', 'destination_invalid');
  end if;
  -- O opt-out é gravado com a regra do nono dígito de celular (eva_record_inbound_optout_core);
  -- confere as duas formas para nunca deixar passar quem pediu para sair.
  v_hash_optout := encode(extensions.digest(private.eva_br_mobile_ninth_digit(
    case when char_length(v_digits) in (10, 11) then '55' || v_digits else v_digits end),
    'sha256'), 'hex');
  v_variants := private.eva_whatsapp_destination_variants(v_digits);

  -- 4. LGPD: quem pediu para sair nunca recebe. Por produto (decisão do dono, 29/10): a
  -- supressão de um produto barra só o envio pelo chip desse produto; a sem produto (antiga ou
  -- de todos) barra tudo; chip sem produto conhecido é barrado por qualquer supressão.
  v_send_product := private.eva_chip_device_product(v_empresa, p_device_id);
  if exists (
    select 1 from public.crm_contact_suppressions suppression
     where suppression.empresa_id = v_empresa and suppression.active
       and suppression.channel in ('all', 'whatsapp')
       and (suppression.product_key is null or v_send_product is null
         or upper(suppression.product_key) = upper(v_send_product))
       and (suppression.destination_hash in (v_hash, v_hash_optout)
         or suppression.lead_id in (
           select identity.lead_id from public.crm_lead_identities identity
            where identity.empresa_id = v_empresa and identity.kind in ('phone', 'phone_br')
              and identity.canonical_value = any (v_variants)))
  ) or exists (
    select 1 from public.crm_contact_preferences preference
      join public.crm_lead_identities identity
        on identity.lead_id = preference.lead_id and identity.empresa_id = preference.empresa_id
     where preference.empresa_id = v_empresa and preference.channel = 'whatsapp'
       and preference.preference = 'opted_out'
       and identity.kind = 'phone' and identity.canonical_value = any (v_variants)
  ) or exists (
    select 1 from public.blacklist entry
     where entry.phone = any (v_variants)
       and (entry.device_id = p_device_id
         or (entry.device_id is null and entry.user_id in (
           select member.user_id from public.crm_empresa_members member
            where member.empresa_id = v_empresa)))
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_opted_out');
  end if;

  -- 5. WhatsApp validado (regra do dono, vale para o Flow do CRM). Aviso interno: só para quem
  -- está cadastrado como destinatário interno da empresa.
  if v_internal and not exists (
    select 1 from private.eva_whatsapp_internal_recipients recipient
     where recipient.empresa_id = v_empresa and recipient.destination_hash = v_hash
       and recipient.active
  ) then
    return jsonb_build_object('allowed', false, 'code', 'internal_recipient_not_registered');
  end if;
  -- Exceção estreita (achado da F3): troca de número em curso, pela regra única da F3
  -- (private.eva_phone_change_destination_pending, 20261031232930): o número novo de um pedido
  -- aberto, ou os dois números de uma troca concluída há até 10 min (o aviso). O código precisa
  -- chegar ao número novo, que ainda não falou com a empresa, a qualquer hora e sem contar no
  -- limite por contato. Flag, efeito externo, opt-out, modo de teste e limite do chip continuam
  -- valendo. Sem a função (F3 fora do trem), não há exceção.
  if p_reason = 'troca_numero'
     and to_regprocedure('private.eva_phone_change_destination_pending(text)') is not null then
    execute 'select private.eva_phone_change_destination_pending($1)'
      into v_phone_change using v_canonical;
    v_phone_change := coalesce(v_phone_change, false);
  end if;
  -- pedido_mobipedidos: resposta a quem escreveu para a loja ou aviso de pedido do próprio
  -- cliente (opt-in no checkout). Esse contato não gera conversa da EVA, então a prova
  -- "já falou com a empresa" não existe no banco; o chip de loja acima é a trava.
  -- Exceção estreita (V1 "Eva Vende", decisão do dono 08/11): a auditoria da venda que não nasceu
  -- no WhatsApp da Eva. Dispensa SÓ esta barreira 5 e só quando private.eva_sale_audit_match acha
  -- a confirmação em aberto deste número (flag eva.vender_primeiro_contato, cotas, uma vez por venda
  -- e por telefone na janela, link da proposta em entrega e, na reserva, o outbox da própria entrega
  -- da proposta). O worker entrega a proposta com o motivo flow_crm; o registro grava
  -- auditoria_venda. Barreiras 1-4 e 6-9 continuam valendo (inclusive modo de teste, horário e
  -- limites). Base: corpo de 20261110900000 (trem 4, pedido_mobipedidos), sem mudar o que ele faz.
  if p_reason in ('flow_crm', 'auditoria_venda') then
    v_confirmation := private.eva_sale_audit_match(v_empresa, v_hash, p_outbox_id);
  end if;
  if not v_phone_change and not v_pedido and v_confirmation is null
     and not private.eva_whatsapp_destination_validated_internal(v_empresa, v_digits) then
    return jsonb_build_object('allowed', false, 'code', 'destination_whatsapp_not_validated');
  end if;

  select * into s from private.eva_whatsapp_transactional_settings st where st.empresa_id = v_empresa;
  if not found then
    s.test_mode := true;
    s.window_start := time '08:00';
    s.window_end := time '20:00';
    s.timezone := 'America/Sao_Paulo';
    s.max_per_contact_day := 2;
    s.max_per_chip_day := 200;
    s.max_per_contact_day_pedidos := 60;
    s.max_per_chip_day_pedidos := 1000;
  end if;

  -- 6. Modo de teste: só o número de teste, dentro da validade.
  if s.test_mode and not exists (
    select 1 from private.eva_whatsapp_transactional_test_destinations test
     where test.empresa_id = v_empresa and test.destination_hash = v_hash
       and test.expires_at > p_at
  ) then
    return jsonb_build_object('allowed', false, 'code', 'destination_not_in_test_list');
  end if;

  -- 7. Horário: a configuração da empresa só estreita a janela de 8h às 20h.
  v_local := p_at at time zone s.timezone;
  -- pedido_mobipedidos não tem janela de horário (delivery noturno).
  if not v_phone_change and not v_pedido
     and (v_local::time < greatest(s.window_start, time '08:00')
       or v_local::time >= least(s.window_end, time '20:00')) then
    return jsonb_build_object('allowed', false, 'code', 'outside_window');
  end if;
  v_day_start := v_local::date::timestamp at time zone s.timezone;

  -- 8 e 9. Limites (serializados por contato quando registra).
  if p_outbox_id is not null then
    if exists (select 1 from private.eva_whatsapp_transactional_log log
                where log.outbox_id = p_outbox_id) then
      return jsonb_build_object('allowed', true, 'code', 'already_reserved');
    end if;
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx:' || v_empresa::text || ':' || v_hash, 0));
    perform pg_advisory_xact_lock(hashtextextended('eva_wa_tx_chip:' || p_device_id::text, 0));
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.empresa_id = v_empresa and log.destination_hash = v_hash
     and (log.reason = 'pedido_mobipedidos') = v_pedido
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  -- (o limite vai para variável: o THEN do CASE fecharia o IF do plpgsql)
  v_limit := case when v_pedido then s.max_per_contact_day_pedidos else s.max_per_contact_day end;
  if v_count >= v_limit and not v_phone_change then
    return jsonb_build_object('allowed', false, 'code', 'contact_daily_limit');
  end if;
  select count(*) into v_count from private.eva_whatsapp_transactional_log log
   where log.device_id = p_device_id
     and (log.reason = 'pedido_mobipedidos') = v_pedido
     and log.sent_at >= v_day_start and log.sent_at < v_day_start + interval '1 day';
  v_limit := case when v_pedido then s.max_per_chip_day_pedidos else s.max_per_chip_day end;
  if v_count >= v_limit then
    return jsonb_build_object('allowed', false, 'code', 'chip_daily_limit');
  end if;
  if not private.eva_chip_pool_allows(p_device_id, 'reply', p_at) then
    return jsonb_build_object('allowed', false, 'code', 'chip_pool_capacity');
  end if;

  if p_outbox_id is not null then
    insert into private.eva_whatsapp_transactional_log
      (empresa_id, device_id, destination_hash, reason, origin, outbox_id, sent_at)
    values (v_empresa, p_device_id, v_hash,
      case when v_confirmation is not null then 'auditoria_venda' else p_reason end,
      p_origin, p_outbox_id, p_at)
    on conflict (outbox_id) do nothing;
    -- Uma vez por venda: a confirmação reservada não abre a exceção de novo.
    if v_confirmation is not null then
      update private.eva_sale_audits
         set status = 'reserved', outbox_id = p_outbox_id, reserved_at = p_at
       where id = v_confirmation and status = 'pending';
    end if;
    return jsonb_build_object('allowed', true, 'code', 'reserved');
  end if;
  return jsonb_build_object('allowed', true, 'code', 'allowed');
end;
$$;
revoke all on function private.eva_whatsapp_transactional_decide(uuid, text, text, text, uuid, timestamptz)
  from public, anon, authenticated, service_role;

-- ── 7. Texto da auditoria (auditMessage da frente J, mesmas variáveis) ───────────────────
-- Mesma regra de src/lib/eva/vender/onboarding-script.ts (auditMessage/saleLine): saudação com o
-- primeiro nome, a venda por origem (vendedor ou canal, plano, valor e forma de pagamento) e as
-- respostas. Termina com o link da proposta (o aceite por CPF + código é a confirmação), o
-- NÃO RECONHEÇO e o SAIR. {{link}} é trocado pelo worker (configuredPatientOrigin).
-- SECURITY DEFINER (justificativa): lê lead, perfil do vendedor e o conteúdo da proposta
-- (private); fica em private, sem GRANT.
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

-- ── 8. Entrega pelo worker: mesmo corpo de 20261031241400, texto da confirmação quando há ─
create or replace function private.eva_sales_proposal_deliveries_claim_at(p_limit integer, p_at timestamptz)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_rows jsonb;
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
    )), '[]'::jsonb)
    into v_rows
    from claimed
    join private.eva_sales_proposals proposal on proposal.id = claimed.proposal_id
    left join public.crm_leads lead on lead.id = proposal.lead_id
    left join private.eva_sale_audits confirmation
      on confirmation.link_id = claimed.id and confirmation.status = 'pending'
     and private.eva_chips_flag(claimed.empresa_id, 'eva.vender_primeiro_contato');
  return v_rows;
end;
$$;
revoke all on function private.eva_sales_proposal_deliveries_claim_at(integer, timestamptz)
  from public, anon, authenticated, service_role;

-- ── 9. Origem padronizada da venda (SALE_ORIGINS do contrato) ────────────────────────────
-- Deriva a origem só dos dados que já existem; os pontos de criação de venda não mudam. Ordem:
--   field_sale   crm_leads.routing_source = 'field_sale' (Campo, frente E2);
--   partner_api  crm_lead_origins.source da API de parceiros (yatta-api / api / parceiro);
--   manual       linha em public.crm_manual_sales para o lead;
--   import       crm_lead_origins.source de importação (import / csv / planilha);
--   seller_portal lead criado pelo próprio vendedor no portal (private.eva_vender_lead_created_by_seller
--                 com o dono atual);
--   whatsapp_eva proposta montada pela Eva no chat (origin_channel EVA), lead nascido da IA/campanha
--                 (routing_source eva_captacao, campaign_qualified_reply ou ai_*) ou conversa do lead
--                 em que o cliente escreveu antes da venda;
--   other        qualquer outro caso (na dúvida).
-- SECURITY DEFINER (justificativa): lê leads, origens, vendas manuais, propostas e conversas sem
-- depender da RLS de quem chama; fica em private, execute só para service_role (frente J).
create or replace function private.eva_sale_origin(p_empresa_id uuid, p_lead_id uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_lead public.crm_leads;
begin
  select * into v_lead from public.crm_leads lead
   where lead.id = p_lead_id and lead.empresa_id = p_empresa_id;
  if not found then return 'other'; end if;

  if v_lead.routing_source = 'field_sale' then return 'field_sale'; end if;
  if exists (select 1 from public.crm_lead_origins origin_row
              where origin_row.lead_id = v_lead.id and origin_row.empresa_id = p_empresa_id
                and origin_row.source ~* '(yatta[-_ ]?api|partner|parceiro|^api|[-_]api$)') then
    return 'partner_api';
  end if;
  if exists (select 1 from public.crm_manual_sales sale
              where sale.lead_id = v_lead.id and sale.empresa_id = p_empresa_id) then
    return 'manual';
  end if;
  if exists (select 1 from public.crm_lead_origins origin_row
              where origin_row.lead_id = v_lead.id and origin_row.empresa_id = p_empresa_id
                and origin_row.source ~* '(import|csv|planilha)') then
    return 'import';
  end if;
  if v_lead.assigned_seller_id is not null
     and private.eva_vender_lead_created_by_seller(v_lead.id, v_lead.assigned_seller_id) then
    return 'seller_portal';
  end if;
  if exists (select 1 from private.eva_sales_proposals proposal
              where proposal.lead_id = v_lead.id and proposal.origin_channel = 'EVA')
     or coalesce(v_lead.routing_source, '') in ('eva_captacao', 'campaign_qualified_reply')
     or coalesce(v_lead.routing_source, '') like 'ai\_%'
     or exists (select 1 from public.conversations conversation
                 join public.messages message on message.conversation_id = conversation.id
                where conversation.id = v_lead.conversation_id and message.role = 'user') then
    return 'whatsapp_eva';
  end if;
  return 'other';
end;
$$;
revoke all on function private.eva_sale_origin(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_sale_origin(uuid, uuid) to service_role;

-- ── 10. Caminho interno da auditoria (RPC do vendedor e frente J) ────────────────────────
-- Devolve exatamente firstContactResultSchema. Ordem: flags, lead, já enviada (lead), mesmo número
-- na janela (already_sent_phone), origem (whatsapp_eva não dispara), opt-out, cliente que já escreveu, proposta aberta. Publica o link da
-- proposta com entrega PENDING (o mesmo núcleo do envio de hoje) e grava a auditoria na mesma
-- transação. p_proposal_id nulo = a proposta aberta mais recente do lead; p_actor_id, quando
-- informado, restringe à proposta desse vendedor. Uma vez por venda.
-- SECURITY DEFINER (justificativa): proposta, links, auditoria, supressões e conversas ficam em
-- private ou fora da RLS de quem chama. Execute só para service_role (frente J); a RPC do vendedor
-- abaixo é DEFINER e a chama depois de conferir o vendedor.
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

-- ── 11. RPC do vendedor (portal) ─────────────────────────────────────────────────────────
-- SECURITY DEFINER (justificativa): chama o caminho interno acima, que lê e grava em private.
-- search_path vazio; confere no corpo que quem chama tem acesso à empresa e é o
-- assigned_seller_id do lead que ele mesmo criou; EXECUTE só para authenticated.
create or replace function public.eva_vendedor_primeiro_contato_enfileirar(
  p_empresa_id uuid, p_lead_id uuid
)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_uid uuid := auth.uid();
begin
  if v_uid is null then
    raise exception 'Você precisa entrar para confirmar a venda.' using errcode = '42501';
  end if;
  if p_empresa_id is null or p_lead_id is null
     or not coalesce(private.crm_has_empresa_access(p_empresa_id), false) then
    return jsonb_build_object('status', 'not_allowed',
      'message', 'Você não tem acesso a esta venda.', 'scheduledFor', null);
  end if;
  if not private.eva_chips_flag(p_empresa_id, 'eva.vender_primeiro_contato') then
    return jsonb_build_object('status', 'disabled',
      'message', 'A confirmação pela Eva ainda não está ligada. Mostre o QR Code para o cliente falar com a Eva.',
      'scheduledFor', null);
  end if;
  if not exists (select 1 from public.crm_leads lead
                  where lead.id = p_lead_id and lead.empresa_id = p_empresa_id)
     or not private.eva_vender_lead_created_by_seller(p_lead_id, v_uid) then
    return jsonb_build_object('status', 'not_allowed',
      'message', 'A Eva só confirma a venda que você mesmo cadastrou no portal.', 'scheduledFor', null);
  end if;
  return private.eva_sale_audit_enqueue(p_empresa_id, p_lead_id, null, v_uid);
end;
$$;
revoke all on function public.eva_vendedor_primeiro_contato_enfileirar(uuid, uuid)
  from public, anon, authenticated, service_role;
grant execute on function public.eva_vendedor_primeiro_contato_enfileirar(uuid, uuid) to authenticated;

notify pgrst, 'reload schema';
commit;
