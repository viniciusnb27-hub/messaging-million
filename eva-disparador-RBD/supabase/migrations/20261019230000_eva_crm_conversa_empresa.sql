-- CRM: conversa só dentro da própria empresa, devolver para a EVA de verdade, telefone
-- duplicado detectado e proposta com o vendedor certo. Teste total do CRM, 18/10/2026.
-- Release scope: eva_crm_conversa_empresa_20261020. Forward-only: nenhuma tabela nova,
-- nenhum dado alterado por esta migration, nenhum efeito externo.
--
-- 1. eva_conversation_takeover / eva_conversation_return_to_ai / eva_conversation_human_send_allowed
--    (SECURITY DEFINER, fora da RLS crm_tenant_isolation) checavam só o acesso ao aparelho:
--    quem tinha acesso a um aparelho que já serviu outra empresa assumia e respondia conversa
--    dessa outra empresa. Agora exigem também private.crm_has_empresa_access(empresa da
--    conversa), a mesma regra da RLS.
-- 2. eva_conversation_return_to_ai voltava agent_paused=false mas deixava status 'transferred'
--    (handoff da IA) ou 'paused'; o process-message só responde conversa 'active', então a
--    EVA nunca mais respondia. Agora a conversa volta para 'active'.
-- 3. errcode '409' não é SQLSTATE válido (o cliente recebia "invalid SQLSTATE code" em vez da
--    mensagem). Passa a 'P0001'.
-- 4. Telefone: sync_crm_lead_identities e crm_find_lead_duplicates usavam '\\D' (casava uma
--    barra literal, não "não dígito"): "+55 (41) 99999-0000" e "5541999990000" não eram o
--    mesmo telefone. Agora só dígitos. Identidades antigas: função
--    private.eva_crm_phone_identity_backfill_20261019 (prévia por padrão, idempotente, só
--    service_role) — NÃO roda nesta migration.
-- 5. eva_seller_proposal_quote só checava capacidade (vinda do papel global): vendedor de outra
--    empresa lia a tabela de preços. Agora exige membro ativo da empresa (ou o dono).
-- 6. eva_seller_proposal_save gravava seller_user_id = quem salvou: quando o dono editava a
--    proposta do vendedor, a venda (e a comissão do contrato pós-pago) ia para o dono. Agora o
--    vendedor é o responsável pelo lead; sem responsável, o vendedor anterior; por fim quem
--    salvou. Toda edição grava no eva_event_ledger quem editou e para qual vendedor.

create or replace function public.eva_conversation_takeover(
  p_conversation_id uuid,
  p_reason_code text,
  p_note text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null then
    raise exception 'Authenticated actor and idempotency key are required' using errcode = '42501';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.crm_has_empresa_access(v_conversation.empresa_id)
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'HUMAN',
    coalesce(nullif(trim(p_reason_code), ''), 'CONVERSATION_TAKEOVER'), nullif(trim(p_note), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  update public.conversations set agent_paused = true, paused_by = 'human' where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.human_takeover', v_receipt.reason_code,
    jsonb_build_object('receipt_id', v_receipt.id, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'HUMAN', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_return_to_ai(
  p_conversation_id uuid,
  p_summary text,
  p_outcome_code text,
  p_next_action text,
  p_customer_expectation text,
  p_idempotency_key text
) returns jsonb
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_actor uuid := auth.uid();
  v_conversation public.conversations;
  v_receipt public.eva_conversation_control_receipts;
  v_human_owner_id uuid;
begin
  if v_actor is null or nullif(trim(p_idempotency_key), '') is null
    or nullif(trim(p_summary), '') is null or nullif(trim(p_outcome_code), '') is null
    or nullif(trim(p_next_action), '') is null then
    raise exception 'Return-to-AI evidence and idempotency key are required' using errcode = '22023';
  end if;
  select * into v_conversation from public.conversations where id = p_conversation_id for update;
  if not found or v_conversation.device_id is null
    or not private.crm_has_empresa_access(v_conversation.empresa_id)
    or not private.user_can_access_device(v_actor, v_conversation.device_id) then
    raise exception 'Conversation is not authorized for this actor' using errcode = '42501';
  end if;
  select * into v_receipt from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id and conversation_id = p_conversation_id
      and idempotency_key = p_idempotency_key;
  if found then return jsonb_build_object('receiptId', v_receipt.id, 'replayed', true, 'controlMode', v_receipt.control_mode); end if;
  if v_conversation.agent_paused is not true then
    raise exception 'Conversation is not under human control' using errcode = 'P0001';
  end if;
  select human_owner_id into v_human_owner_id
    from public.eva_conversation_control_receipts
    where empresa_id = v_conversation.empresa_id
      and conversation_id = p_conversation_id
      and control_mode = 'HUMAN'
    order by created_at desc
    limit 1;
  if v_human_owner_id is distinct from v_actor then
    raise exception 'Only the current human owner can return this conversation to EVA' using errcode = '42501';
  end if;
  insert into public.eva_conversation_control_receipts(
    empresa_id, conversation_id, human_owner_id, control_mode, reason_code, summary, outcome_code, next_action, customer_expectation, idempotency_key
  ) values (
    v_conversation.empresa_id, p_conversation_id, v_actor, 'AI', 'CONVERSATION_RETURN_TO_AI', trim(p_summary), trim(p_outcome_code), trim(p_next_action), nullif(trim(p_customer_expectation), ''), p_idempotency_key
  ) returning * into v_receipt;
  perform set_config('app.eva_conversation_control_write', 'on', true);
  -- A handed-off ('transferred') or paused conversation goes back to 'active', the only status
  -- process-message answers. Closed or archived conversations keep their status.
  update public.conversations
    set agent_paused = false,
        paused_by = 'none',
        status = case when status in ('transferred', 'paused') then 'active' else status end
    where id = p_conversation_id;
  insert into public.eva_event_ledger(empresa_id, aggregate_type, aggregate_id, event_type, reason_code, payload, actor_user_id)
  values (v_conversation.empresa_id, 'conversation', p_conversation_id, 'conversation.returned_to_ai', 'CONVERSATION_RETURN_TO_AI',
    jsonb_build_object('receipt_id', v_receipt.id, 'previous_status', v_conversation.status, 'external_effects', false), v_actor);
  return jsonb_build_object('receiptId', v_receipt.id, 'replayed', false, 'controlMode', 'AI', 'externalEffects', false);
end;
$$;

create or replace function public.eva_conversation_human_send_allowed(p_conversation_id uuid)
returns boolean language sql security definer set search_path=pg_catalog,public,private as $$
 select exists(select 1 from public.conversations c where c.id=p_conversation_id and c.archived_at is null
  and c.agent_paused is true and c.device_id is not null
  and private.crm_has_empresa_access(c.empresa_id)
  and private.user_can_access_device((select auth.uid()),c.device_id));
$$;

revoke all on function public.eva_conversation_takeover(uuid, text, text, text) from public, anon;
revoke all on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) from public, anon;
revoke all on function public.eva_conversation_human_send_allowed(uuid) from public, anon;
grant execute on function public.eva_conversation_takeover(uuid, text, text, text) to authenticated;
grant execute on function public.eva_conversation_return_to_ai(uuid, text, text, text, text, text) to authenticated;
grant execute on function public.eva_conversation_human_send_allowed(uuid) to authenticated;

-- Phone identities: digits only.
create or replace function private.sync_crm_lead_identities()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  normalized_phone text;
  normalized_email text;
begin
  normalized_phone := regexp_replace(coalesce(new.contact_number, ''), '[^0-9]', '', 'g');
  normalized_email := lower(btrim(coalesce(new.primary_email, '')));

  if normalized_phone <> '' then
    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, last_seen_at
    )
    values (
      new.empresa_id, new.id, 'phone', normalized_phone, new.contact_number, now()
    )
    on conflict (empresa_id, kind, canonical_value) do update
      set display_value = excluded.display_value,
          last_seen_at = now();
  end if;

  if normalized_email <> '' then
    insert into public.crm_lead_identities (
      empresa_id, lead_id, kind, canonical_value, display_value, last_seen_at
    )
    values (
      new.empresa_id, new.id, 'email', normalized_email, new.primary_email, now()
    )
    on conflict (empresa_id, kind, canonical_value) do update
      set display_value = excluded.display_value,
          last_seen_at = now();
  end if;

  return new;
end
$$;
revoke all on function private.sync_crm_lead_identities() from public, anon, authenticated;
grant execute on function private.sync_crm_lead_identities() to service_role;

create or replace function public.crm_find_lead_duplicates(p_lead_id uuid)
returns table (
  lead_id uuid,
  contact_name text,
  contact_number text,
  primary_email text,
  matched_on text[]
)
language sql
stable
security invoker
set search_path = public, private
as $$
  with target as (
    select lead.*,
           regexp_replace(coalesce(lead.contact_number, ''), '[^0-9]', '', 'g') as normalized_phone,
           lower(btrim(coalesce(lead.primary_email, ''))) as normalized_email
    from public.crm_leads lead
    where lead.id = p_lead_id
      and private.crm_has_empresa_access(lead.empresa_id)
  )
  select candidate.id,
         candidate.contact_name,
         candidate.contact_number,
         candidate.primary_email,
         array_remove(array[
           case when target.normalized_phone <> ''
                     and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
                then 'phone' end,
           case when target.normalized_email <> ''
                     and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
                then 'email' end
         ], null)::text[]
  from target
  join public.crm_leads candidate
    on candidate.empresa_id = target.empresa_id
   and candidate.id <> target.id
  where (
      target.normalized_phone <> ''
      and regexp_replace(coalesce(candidate.contact_number, ''), '[^0-9]', '', 'g') = target.normalized_phone
    ) or (
      target.normalized_email <> ''
      and lower(btrim(coalesce(candidate.primary_email, ''))) = target.normalized_email
    )
  order by candidate.updated_at desc, candidate.id
  limit 25
$$;
revoke all on function public.crm_find_lead_duplicates(uuid) from public, anon;
grant execute on function public.crm_find_lead_duplicates(uuid) to authenticated, service_role;

-- Repairs phone identities written with the old regex, one company at a time. Preview by
-- default (p_apply=false changes nothing). Idempotent: a second run finds nothing to do.
-- Never deletes: an identity whose digits already belong to another row is only counted
-- (collision) and left for a person to decide. Not run by this migration.
create or replace function private.eva_crm_phone_identity_backfill_20261019(
  p_empresa_id uuid,
  p_apply boolean default false,
  p_limit integer default 500
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 500), 1), 5000);
  v_row record;
  v_digits text;
  v_normalized integer := 0;
  v_collisions integer := 0;
  v_empty integer := 0;
  v_missing integer := 0;
  v_inserted integer := 0;
begin
  if p_empresa_id is null then
    raise exception 'empresa_required' using errcode = '22023';
  end if;

  for v_row in
    select identity_row.id, identity_row.canonical_value
    from public.crm_lead_identities identity_row
    where identity_row.empresa_id = p_empresa_id
      and identity_row.kind = 'phone'
      and identity_row.canonical_value ~ '[^0-9]'
    order by identity_row.id
    limit v_limit
  loop
    v_digits := regexp_replace(v_row.canonical_value, '[^0-9]', '', 'g');
    if v_digits = '' then
      v_empty := v_empty + 1;
    elsif exists (
      select 1 from public.crm_lead_identities other
      where other.empresa_id = p_empresa_id and other.kind = 'phone'
        and other.canonical_value = v_digits
    ) then
      v_collisions := v_collisions + 1;
    else
      v_normalized := v_normalized + 1;
      if p_apply then
        update public.crm_lead_identities set canonical_value = v_digits where id = v_row.id;
      end if;
    end if;
  end loop;

  select count(*) into v_missing
  from (
    select distinct regexp_replace(lead.contact_number, '[^0-9]', '', 'g') as digits
    from public.crm_leads lead
    where lead.empresa_id = p_empresa_id
      and regexp_replace(coalesce(lead.contact_number, ''), '[^0-9]', '', 'g') <> ''
      and not exists (
        select 1 from public.crm_lead_identities identity_row
        where identity_row.empresa_id = p_empresa_id and identity_row.kind = 'phone'
          and identity_row.canonical_value in (
            regexp_replace(lead.contact_number, '[^0-9]', '', 'g'), lead.contact_number)
      )
    limit v_limit
  ) missing;

  if p_apply then
    with candidates as (
      select distinct on (regexp_replace(lead.contact_number, '[^0-9]', '', 'g'))
        lead.id, lead.contact_number, regexp_replace(lead.contact_number, '[^0-9]', '', 'g') as digits
      from public.crm_leads lead
      where lead.empresa_id = p_empresa_id
        and regexp_replace(coalesce(lead.contact_number, ''), '[^0-9]', '', 'g') <> ''
        and not exists (
          select 1 from public.crm_lead_identities identity_row
          where identity_row.empresa_id = p_empresa_id and identity_row.kind = 'phone'
            and identity_row.canonical_value in (
              regexp_replace(lead.contact_number, '[^0-9]', '', 'g'), lead.contact_number)
        )
      order by regexp_replace(lead.contact_number, '[^0-9]', '', 'g'), lead.created_at, lead.id
      limit v_limit
    )
    insert into public.crm_lead_identities (empresa_id, lead_id, kind, canonical_value, display_value)
    select p_empresa_id, candidates.id, 'phone', candidates.digits, candidates.contact_number
    from candidates
    on conflict (empresa_id, kind, canonical_value) do nothing;
    get diagnostics v_inserted = row_count;
  end if;

  return jsonb_build_object(
    'empresaId', p_empresa_id,
    'mode', case when p_apply then 'apply' else 'preview' end,
    'normalized', v_normalized,
    'collisions', v_collisions,
    'emptyAfterNormalization', v_empty,
    'missingLeadPhones', v_missing,
    'inserted', v_inserted,
    'deleted', 0,
    'externalEffects', false
  );
end;
$$;
revoke all on function private.eva_crm_phone_identity_backfill_20261019(uuid, boolean, integer)
  from public, anon, authenticated;
grant execute on function private.eva_crm_phone_identity_backfill_20261019(uuid, boolean, integer)
  to service_role;

create or replace function public.eva_seller_proposal_quote(
  p_empresa_id uuid,
  p_customer_kind text,
  p_plan_code text,
  p_lives integer
)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
begin
  if v_user is null or not (
    coalesce(private.eva_is_active_single_owner(v_user), false)
    or (
      exists (
        select 1
        from public.crm_empresa_members member
        join public.crm_empresas empresa on empresa.id = member.empresa_id and empresa.active
        where member.empresa_id = p_empresa_id and member.user_id = v_user and member.active
      )
      and 'sales.proposal.manage' = any(private.eva_effective_capabilities(p_empresa_id, v_user))
    )
  ) then
    raise exception 'sales_proposal_not_allowed' using errcode = '42501';
  end if;
  return private.eva_sales_proposal_price(p_empresa_id, p_customer_kind, p_plan_code, p_lives);
end;
$function$;
revoke all on function public.eva_seller_proposal_quote(uuid, text, text, integer) from public, anon, service_role;
grant execute on function public.eva_seller_proposal_quote(uuid, text, text, integer) to authenticated;

create or replace function public.eva_seller_proposal_save(p_empresa_id uuid, p_input jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_user uuid := auth.uid();
  v_lead public.crm_leads;
  v_kind text := upper(coalesce(p_input->>'customerKind', ''));
  v_plan text := upper(coalesce(p_input->>'planCode', ''));
  v_billing text := upper(coalesce(nullif(p_input->>'billingMode', ''), 'PREPAID'));
  v_cpf text := regexp_replace(coalesce(p_input->>'holderCpf', ''), '[^0-9]', '', 'g');
  v_cnpj text := nullif(regexp_replace(coalesce(p_input->>'companyCnpj', ''), '[^0-9]', '', 'g'), '');
  v_company text := nullif(btrim(coalesce(p_input->>'companyLegalName', '')), '');
  v_send boolean := coalesce((p_input->>'send')::boolean, false);
  v_nr1 boolean := coalesce((p_input->>'nr1Interest')::boolean, false);
  v_lives_input integer;
  v_price jsonb;
  v_existing private.eva_sales_proposals;
  v_saved private.eva_sales_proposals;
begin
  if jsonb_typeof(p_input) is distinct from 'object'
    or p_input - array['leadId', 'customerKind', 'planCode', 'lives', 'billingMode', 'nr1Interest',
      'holderCpf', 'companyCnpj', 'companyLegalName', 'send'] <> '{}'::jsonb then
    raise exception 'sales_proposal_unknown_fields' using errcode = '22023';
  end if;
  v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, (p_input->>'leadId')::uuid);

  if p_input ? 'lives' and jsonb_typeof(p_input->'lives') = 'number' then
    v_lives_input := (p_input->>'lives')::integer;
  end if;
  v_price := private.eva_sales_proposal_price(p_empresa_id, v_kind, v_plan, v_lives_input);

  if v_billing not in ('PREPAID', 'POSTPAID') or (v_billing = 'POSTPAID' and v_kind <> 'COMPANY') then
    raise exception 'sales_proposal_billing_mode_invalid' using errcode = '22023';
  end if;
  if not private.eva_clinic_valid_cpf(v_cpf) then
    raise exception 'sales_proposal_holder_cpf_invalid' using errcode = '22023';
  end if;
  if v_kind = 'COMPANY' then
    if v_cnpj is null or not private.eva_cnpj_checksum_valid(v_cnpj) then
      raise exception 'sales_proposal_company_cnpj_invalid' using errcode = '22023';
    end if;
    if v_company is null or length(v_company) < 2 or length(v_company) > 200 then
      raise exception 'sales_proposal_company_name_required' using errcode = '22023';
    end if;
  else
    v_cnpj := null;
    v_company := null;
  end if;

  perform pg_advisory_xact_lock(hashtextextended('sales.proposal:' || v_lead.id::text, 0));
  select proposal.* into v_existing
  from private.eva_sales_proposals proposal
  where proposal.lead_id = v_lead.id and proposal.status in ('DRAFT', 'SENT', 'ACCEPTED')
  for update;

  if found and v_existing.status = 'ACCEPTED' then
    raise exception 'sales_proposal_already_accepted' using errcode = '55000';
  end if;

  if found then
    update private.eva_sales_proposals
    set seller_user_id = coalesce(v_lead.assigned_seller_id, v_existing.seller_user_id, v_user),
        customer_kind = v_kind,
        plan_code = v_plan,
        lives = (v_price->>'lives')::integer,
        unit_amount_cents = (v_price->>'unitAmountCents')::integer,
        monthly_amount_cents = (v_price->>'monthlyAmountCents')::bigint,
        price_tier = v_price->'tier',
        billing_mode = v_billing,
        nr1_interest = v_nr1,
        holder_cpf_digits = v_cpf,
        company_cnpj_digits = v_cnpj,
        company_legal_name = v_company,
        status = case when v_send then 'SENT' else 'DRAFT' end,
        sent_at = case when v_send then now() else null end,
        valid_until = case when v_send then current_date + 7 else null end,
        revision = revision + 1,
        updated_at = now()
    where id = v_existing.id
    returning * into v_saved;
    -- Who edited, and for which seller: an owner edit never takes the seller's sale.
    insert into public.eva_event_ledger (empresa_id, aggregate_type, aggregate_id, event_type, payload, actor_user_id)
    values (p_empresa_id, 'sales_proposal', v_saved.id, 'sales.proposal.edited',
      jsonb_build_object('proposalId', v_saved.id, 'revision', v_saved.revision,
        'sellerUserId', v_saved.seller_user_id, 'previousSellerUserId', v_existing.seller_user_id,
        'editorUserId', v_user, 'editedByOther', v_saved.seller_user_id is distinct from v_user,
        'externalEffects', false),
      v_user);
  else
    insert into private.eva_sales_proposals (
      empresa_id, lead_id, seller_user_id, customer_kind, plan_code, lives, unit_amount_cents,
      monthly_amount_cents, price_tier, billing_mode, nr1_interest, holder_cpf_digits,
      company_cnpj_digits, company_legal_name, status, sent_at, valid_until
    ) values (
      p_empresa_id, v_lead.id, coalesce(v_lead.assigned_seller_id, v_user), v_kind, v_plan, (v_price->>'lives')::integer,
      (v_price->>'unitAmountCents')::integer, (v_price->>'monthlyAmountCents')::bigint,
      v_price->'tier', v_billing, v_nr1, v_cpf, v_cnpj, v_company,
      case when v_send then 'SENT' else 'DRAFT' end,
      case when v_send then now() else null end,
      case when v_send then current_date + 7 else null end
    )
    returning * into v_saved;
  end if;

  insert into public.crm_lead_audit_events (empresa_id, lead_id, actor_user_id, source, action, metadata)
  values (p_empresa_id, v_lead.id, v_user, 'eva_v11',
    case when v_send then 'lead_proposal_sent' else 'lead_proposal_saved' end,
    jsonb_build_object('proposalId', v_saved.id, 'revision', v_saved.revision,
      'customerKind', v_saved.customer_kind, 'planCode', v_saved.plan_code, 'lives', v_saved.lives,
      'monthlyAmountCents', v_saved.monthly_amount_cents, 'billingMode', v_saved.billing_mode,
      'nr1Interest', v_saved.nr1_interest));

  return private.eva_sales_proposal_json(v_saved);
end;
$function$;
revoke all on function public.eva_seller_proposal_save(uuid, jsonb) from public, anon, service_role;
grant execute on function public.eva_seller_proposal_save(uuid, jsonb) to authenticated;
