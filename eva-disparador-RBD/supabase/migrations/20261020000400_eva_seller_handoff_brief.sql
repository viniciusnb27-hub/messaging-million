-- Ergonomia do handoff B2B: o que o vendedor da franquia precisa ver num só
-- lugar quando a IA transfere um lead.
--
-- Today the seller opens the Inbox to discover what the AI already learned
-- (vidas, tipo, CNPJ, what was said) and cannot see whether the proposal was
-- paid (contracts and installments are C-Level/reporting only under RLS).
-- This RPC returns, for the seller's OWN leads only (same authorization as the
-- proposal RPCs: private.eva_sales_proposal_actor_lead), a compact brief:
-- captured data (documents masked), the last lines of the transferred
-- conversation, the open proposal and the payment state of its contract.
-- Read-only; nothing is written.

begin;

create or replace function public.eva_seller_handoff_briefs(p_empresa_id uuid, p_lead_ids uuid[])
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $function$
declare
  v_lead_id uuid;
  v_lead public.crm_leads;
  v_conv public.conversations;
  v_data jsonb;
  v_proposal private.eva_sales_proposals;
  v_contract public.eva_finance_contracts;
  v_first public.eva_finance_installments;
  v_paid integer;
  v_out jsonb := '[]'::jsonb;
  v_messages jsonb;
  v_last_customer text;
begin
  if auth.uid() is null then
    raise exception 'sales_proposal_session_required' using errcode = '42501';
  end if;
  if p_lead_ids is null or cardinality(p_lead_ids) = 0 or cardinality(p_lead_ids) > 20 then
    raise exception 'handoff_brief_invalid_request' using errcode = '22023';
  end if;

  foreach v_lead_id in array p_lead_ids loop
    begin
      v_lead := private.eva_sales_proposal_actor_lead(p_empresa_id, v_lead_id);
    exception when others then
      -- Not the caller's lead (or no session): skip silently, never leak.
      continue;
    end;

    v_conv := null; v_data := '{}'::jsonb; v_messages := '[]'::jsonb; v_last_customer := null;
    if v_lead.conversation_id is not null then
      select * into v_conv from public.conversations where id = v_lead.conversation_id;
      v_data := coalesce(v_conv.lead_data, '{}'::jsonb);
      select coalesce(jsonb_agg(jsonb_build_object(
               'role', m.role, 'text', left(coalesce(m.content, ''), 160), 'at', m.created_at
             ) order by m.created_at), '[]'::jsonb)
        into v_messages
        from (select role, content, created_at from public.messages
               where conversation_id = v_lead.conversation_id and coalesce(content, '') <> ''
               order by created_at desc limit 6) m;
      select left(m.content, 160) into v_last_customer
        from public.messages m
       where m.conversation_id = v_lead.conversation_id and m.role = 'user' and coalesce(m.content, '') <> ''
       order by m.created_at desc limit 1;
    end if;

    select * into v_proposal from private.eva_sales_proposals p
     where p.lead_id = v_lead.id and p.empresa_id = p_empresa_id
       and p.status in ('DRAFT', 'SENT', 'ACCEPTED', 'CONFIRMED')
     order by p.created_at desc limit 1;

    v_contract := null; v_first := null; v_paid := 0;
    if v_proposal.contract_id is not null then
      select * into v_contract from public.eva_finance_contracts where id = v_proposal.contract_id;
      select * into v_first from public.eva_finance_installments i
       where i.contract_id = v_proposal.contract_id order by i.installment_number limit 1;
      select count(*) into v_paid from public.eva_finance_installments i
       where i.contract_id = v_proposal.contract_id and i.status = 'paid';
    end if;

    v_out := v_out || jsonb_build_object(
      'leadId', v_lead.id,
      'contactName', v_lead.contact_name,
      'conversationId', v_lead.conversation_id,
      'transferredAt', case when v_conv.id is null then v_lead.updated_at else v_conv.updated_at end,
      'captured', jsonb_build_object(
        'vidas', v_data->>'vidas',
        'tipoCliente', v_data->>'tipo_cliente',
        'nome', coalesce(v_data->>'name', v_data->>'nome'),
        'email', v_data->>'email',
        'cpfMasked', case when coalesce(v_data->>'cpf', '') <> ''
          then '***.' || substr(regexp_replace(v_data->>'cpf', '\D', '', 'g'), 4, 3) || '.***-' || right(regexp_replace(v_data->>'cpf', '\D', '', 'g'), 2) else null end,
        'cnpjMasked', case when coalesce(v_data->>'cnpj', '') <> ''
          then left(regexp_replace(v_data->>'cnpj', '\D', '', 'g'), 2) || '.***.***/****-' || right(regexp_replace(v_data->>'cnpj', '\D', '', 'g'), 2) else null end,
        'empresa', coalesce(v_data->>'empresa', v_data->>'company', v_data->>'razao_social')
      ),
      'lastMessages', v_messages,
      'lastCustomerMessage', v_last_customer,
      'proposal', case when v_proposal.id is null then null else jsonb_build_object(
        'proposalId', v_proposal.id,
        'status', case when v_proposal.status = 'SENT' and v_proposal.valid_until < current_date then 'EXPIRED' else v_proposal.status end,
        'validUntil', v_proposal.valid_until,
        'monthlyAmountCents', v_proposal.monthly_amount_cents,
        'billingMode', v_proposal.billing_mode,
        'lives', v_proposal.lives
      ) end,
      'payment', case when v_contract.id is null then null else jsonb_build_object(
        'contractStatus', v_contract.status,
        'firstInstallmentStatus', v_first.status,
        'firstInstallmentDueDate', v_first.due_date,
        'paidInstallments', v_paid
      ) end
    );
  end loop;
  return v_out;
end;
$function$;

revoke all on function public.eva_seller_handoff_briefs(uuid, uuid[]) from public, anon, service_role;
grant execute on function public.eva_seller_handoff_briefs(uuid, uuid[]) to authenticated;

comment on function public.eva_seller_handoff_briefs(uuid, uuid[]) is
  'Seller brief for own leads handed over by the AI: captured data (masked documents), last conversation lines, open proposal and payment state. Read-only; authorization = private.eva_sales_proposal_actor_lead.';

commit;
