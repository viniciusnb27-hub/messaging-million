-- Trem vender, frente cobranca (1.3-A): "cobrança abandonada" nunca dispara. Flag nova
-- eva.cobranca_abertos_checkout, desligada.
--
-- Nove leitores exigem eva_finance_payments.status='pending', mas nada grava esse status: a tabela só
-- recebe 'confirmed'. O link de pagamento de verdade fica no período da assinatura
-- (eva_patient_plan_subscription_periods.payment_url) ou no intent do checkout (checkout_url).
--
-- O que entra: private.eva_finance_open_charges, fonte única da cobrança aberta com link. Cada leitor
-- ganha essa fonte AO LADO da leitura antiga, que fica como está.
--
-- Nada novo sai com as flags atuais. Com a flag desligada a função devolve vazio, e todo leitor
-- responde o mesmo de hoje. Isso vale inclusive com eva.billing_dunning e eva.cobranca_regras_dono
-- ligadas. Ligar esta flag faz o follow-up e os fluxos enxergarem PIX não pago: a mensagem ainda passa
-- pelas travas de sempre (eva_followup_settings, fluxo publicado, WhatsApp transacional em test_mode).
--
-- Mensalidade não é cobrança abandonada. Follow-up, gatilhos do Flow e contexto da IA só olham o 1º
-- pagamento (first_payment): quem já pagou alguma parcela é da régua única. Segunda via e link do
-- aviso transacional olham qualquer cobrança aberta, porque são pedidos do próprio cliente.
--
-- subject_ref do follow-up e chave de matrícula do Flow usam o id da parcela, sem colidir com o id de
-- pagamento da leitura antiga.
--
-- SECURITY DEFINER (justificativa): lê tabelas do schema private (períodos e intents), sem grant para
-- papéis da API; search_path vazio e EXECUTE revogado de todos. Os remendos mantêm OID, dono e GRANT de
-- cada leitor. Migration só aditiva.
--
-- dono: a Diretoria liga eva.cobranca_abertos_checkout por empresa depois de conferir a lista de cobranças abertas.
begin;

insert into private.eva_feature_flag_defaults(flag_key, enabled, config) values
  ('eva.cobranca_abertos_checkout', false, '{}'::jsonb)
on conflict (flag_key) do nothing;

create function private.eva_finance_open_charges(p_empresa uuid)
returns table(installment_id uuid, contract_id uuid, customer_id uuid, source_lead_id uuid, payment_url text,
  created_at timestamptz, due_date date, installment_number integer, amount_cents bigint, installment_status text,
  first_payment boolean)
language sql stable security definer set search_path='' as $$
  select n.id, k.id, k.customer_id, k.source_lead_id, src.payment_url, src.created_at, n.due_date,
         n.installment_number::integer, n.amount_cents::bigint, n.status::text,
         not exists (select 1 from public.eva_finance_installments n2
                       join public.eva_finance_payments p2 on p2.installment_id = n2.id
                      where n2.contract_id = k.id and p2.status = 'confirmed')
    from public.eva_finance_installments n
    join public.eva_finance_contracts k on k.id = n.contract_id and k.empresa_id = n.empresa_id
    join lateral (
      select p.payment_url, coalesce(it.created_at, n.created_at) as created_at
        from private.eva_patient_plan_subscription_periods p
        left join private.eva_finance_accepted_sale_checkout_intents it on it.installment_id = n.id
       where p.installment_id = n.id and p.status in ('PENDING', 'OVERDUE') and p.payment_url is not null
      union all
      -- Sem período com link: o link do checkout, se a cobrança não foi encerrada no período.
      select it.checkout_url, it.created_at
        from private.eva_finance_accepted_sale_checkout_intents it
       where it.installment_id = n.id and it.status = 'CREATED' and it.checkout_url is not null
         and not exists (select 1 from private.eva_patient_plan_subscription_periods p
                          where p.installment_id = n.id
                            and (p.payment_url is not null or p.status not in ('PENDING', 'OVERDUE')))
      limit 1
    ) src on true
   where private.eva_chips_flag(p_empresa, 'eva.cobranca_abertos_checkout')
     and n.empresa_id = p_empresa
     and n.status in ('pending', 'overdue', 'partial')
     and k.cancelled_at is null and k.status in ('draft', 'active')
     and not exists (select 1 from public.eva_finance_payments pay
                      where pay.installment_id = n.id and pay.status = 'confirmed')
$$;
revoke all on function private.eva_finance_open_charges(uuid) from public, anon, authenticated, service_role;

-- Remendo de fragmento exato de uma linha: falha se o trecho não aparecer exatamente uma vez.
-- O segundo par existe para o remendo que abre e fecha um parêntese em pontos distantes: os dois
-- trechos precisam entrar na mesma recriação, porque a função só compila com os dois.
create function private.eva_cobranca_open_charges_patch(
  p_target regprocedure, p_old text, p_new text, p_old2 text default null, p_new2 text default null
)
returns void language plpgsql set search_path='' as $$
declare v_def text := pg_catalog.pg_get_functiondef(p_target); v_acl aclitem[]; v_owner oid;
begin
  select p.proacl, p.proowner into v_acl, v_owner from pg_catalog.pg_proc p where p.oid = p_target;
  if strpos(v_def, p_old) = 0 or strpos(substr(v_def, strpos(v_def, p_old) + length(p_old)), p_old) > 0 then
    raise exception 'open_charges_patch_mismatch: %', p_target;
  end if;
  v_def := replace(v_def, p_old, p_new);
  if p_old2 is not null then
    if strpos(v_def, p_old2) = 0 or strpos(substr(v_def, strpos(v_def, p_old2) + length(p_old2)), p_old2) > 0 then
      raise exception 'open_charges_patch_mismatch: %', p_target;
    end if;
    v_def := replace(v_def, p_old2, p_new2);
  end if;
  execute v_def;
  if not exists (select 1 from pg_catalog.pg_proc p where p.oid = p_target
      and p.proacl is not distinct from v_acl and p.proowner = v_owner) then
    raise exception 'open_charges_patch_identity_changed: %', p_target;
  end if;
end; $$;
revoke all on function private.eva_cobranca_open_charges_patch(regprocedure, text, text, text, text)
  from public, anon, authenticated, service_role;

-- Follow-up, passo 1 (30 min).
select private.eva_cobranca_open_charges_patch('private.eva_followup_candidates_raw(integer)'::regprocedure,
$o$where t.touch_kind = 'payment_abandoned' and t.subject_ref = pay.id::text)$o$,
$n$where t.touch_kind = 'payment_abandoned' and t.subject_ref = pay.id::text)
      union all
      -- 20261109110001: PIX do 1º pagamento gerado e não pago, pelo link do período ou do checkout.
      select 'payment_abandoned', 1, oc.installment_id::text, e.id, oc.created_at, e.contact_name, oc.payment_url, null
      from private.eva_finance_open_charges(s.empresa_id) oc
      join public.eva_finance_customers cu on cu.id = oc.customer_id and cu.empresa_id = s.empresa_id
      join eligible e on e.digits = regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') and e.digits <> ''
      where e.gap_ok and oc.first_payment
        and oc.created_at < now() - make_interval(mins => s.payment_delay_minutes)
        and oc.created_at > now() - interval '2 days'
        and not exists (select 1 from private.eva_followup_touches t
                         where t.touch_kind = 'payment_abandoned' and t.subject_ref = oc.installment_id::text)$n$);

-- Follow-up, passo 2 (24 h): mesma regra do passo 2 de 20261027160000, pela fonte nova.
select private.eva_cobranca_open_charges_patch('private.eva_followup_payment_reminders(integer)'::regprocedure,
$o$limit v_limit;$o$,
$n$limit v_limit;

    return query
    select 'payment_abandoned'::text, 2, oc.installment_id::text, s.empresa_id, c.id, oc.created_at, tpl.body,
           jsonb_build_object(
             'nome', case when nullif(btrim(split_part(coalesce(c.contact_name, ''), ' ', 1)), '') is null
                          then '' else ' ' || btrim(split_part(c.contact_name, ' ', 1)) end,
             'link', oc.payment_url)
    from private.eva_finance_open_charges(s.empresa_id) oc
    join public.eva_finance_customers cu on cu.id = oc.customer_id and cu.empresa_id = s.empresa_id
    join public.conversations c
      on c.empresa_id = s.empresa_id
     and regexp_replace(c.contact_number, '\D', '', 'g') = regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g')
     and regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g') <> ''
    cross join lateral (select t.body from private.eva_followup_templates t
                         where t.touch_kind = 'payment_abandoned' and t.step_no = 2 and t.active
                           and (t.empresa_id = s.empresa_id or t.empresa_id is null)
                         order by t.empresa_id nulls last limit 1) tpl
    where oc.first_payment
      and oc.created_at < now() - make_interval(mins => s.payment_reminder_minutes)
      and oc.created_at > now() - interval '2 days'
      and c.status = 'active' and not c.agent_paused and c.device_id is not null
      and c.archived_at is null and coalesce(c.last_message_at, c.created_at) > now() - interval '10 days'
      and exists (select 1 from private.eva_followup_touches t1
                   where t1.touch_kind = 'payment_abandoned' and t1.step_no = 1
                     and t1.subject_ref = oc.installment_id::text and t1.created_at < now() - interval '6 hours')
      and not exists (select 1 from private.eva_followup_touches t2
                       where t2.touch_kind = 'payment_abandoned' and t2.step_no = 2
                         and t2.subject_ref = oc.installment_id::text)
      and (select count(*) from private.eva_followup_touches t
            where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
              and t.created_at > now() - interval '30 days') < s.max_touches
      and not exists (select 1 from private.eva_followup_touches t
                       where t.conversation_id = c.id and t.status in ('CLAIMED', 'SENT')
                         and t.created_at > now() - make_interval(mins => s.min_gap_minutes))
    order by oc.created_at
    limit v_limit;$n$);

-- Flow: fato "link não pago há quantas horas".
select private.eva_cobranca_open_charges_patch('private.eva_flow_lead_facts(uuid)'::regprocedure,
$o$'link_nao_pago_horas', (select round($o$,
$n$'link_nao_pago_horas', coalesce((select round(extract(epoch from now()-min(oc.created_at))/3600)
        from private.eva_finance_open_charges(l.empresa_id) oc where oc.source_lead_id=l.id and oc.first_payment),
      (select round($n$,
$o$and i.status in ('pending','overdue','partial')),$o$,
$n$and i.status in ('pending','overdue','partial'))),$n$);

-- Flow: gatilhos link_gerado_nao_pago e pix_vencido.
select private.eva_cobranca_open_charges_patch('private.eva_flow_enroll_company(uuid)'::regprocedure,
$o$elsif f.ev='vencimento_proximo' then$o$,
$n$-- 20261109110001: a mesma regra pela fonte nova; a chave usa o id da parcela.
      if f.ev='link_gerado_nao_pago' then
        for x in select oc.source_lead_id lead_id, oc.installment_id pay_id from private.eva_finance_open_charges(p_empresa) oc
           where oc.source_lead_id is not null and oc.first_payment and oc.created_at > v_pub
             and oc.created_at < now()-make_interval(secs => (v_horas*3600)::integer)
           limit 500 loop
          if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'link:'||x.pay_id) is not null then v_n:=v_n+1; end if;
        end loop;
      end if;
    elsif f.ev='vencimento_proximo' then$n$);
select private.eva_cobranca_open_charges_patch('private.eva_flow_enroll_company(uuid)'::regprocedure,
$o$elsif f.ev='em_atraso_dias' then$o$,
$n$-- 20261109110001: a mesma regra pela fonte nova; só o 1º pagamento.
      if f.ev='pix_vencido' then
        for x in select oc.source_lead_id lead_id, oc.installment_id pay_id from private.eva_finance_open_charges(p_empresa) oc
           where oc.source_lead_id is not null and oc.first_payment and oc.created_at > v_pub
             and oc.due_date < (now() at time zone 'America/Sao_Paulo')::date
             and coalesce(public.eva_client_status_resolve(p_empresa, oc.source_lead_id)->>'status','')
                 not in ('CANCELADO','CORTESIA','DEGUSTACAO','DEPENDENTE')
           limit 500 loop
          if private.eva_flow_enroll(f.id, x.lead_id, f.ev, 'pixvenc:'||x.pay_id) is not null then v_n:=v_n+1; end if;
        end loop;
      end if;
    elsif f.ev='em_atraso_dias' then$n$);

-- Flow: link da cobrança em aberto (segunda via).
create or replace function private.eva_flow_open_payment_url(p_empresa uuid, p_lead uuid)
returns text language sql stable security definer set search_path='' as $$
  select coalesce(
    (select pay.payment_url from public.eva_finance_payments pay
      join public.eva_finance_installments i on i.id=pay.installment_id
      join public.eva_finance_contracts k on k.id=i.contract_id
     where k.empresa_id=p_empresa and k.source_lead_id=p_lead and pay.status='pending' and pay.payment_url is not null
       and i.status in ('pending','overdue','partial')
     order by i.due_date, pay.created_at desc limit 1),
    (select oc.payment_url from private.eva_finance_open_charges(p_empresa) oc
      where oc.source_lead_id=p_lead order by oc.due_date, oc.created_at desc limit 1))
$$;
revoke all on function private.eva_flow_open_payment_url(uuid,uuid) from public,anon,authenticated,service_role;

-- WhatsApp transacional: link do aviso de pagamento.
select private.eva_cobranca_open_charges_patch('private.eva_whatsapp_link_requests_claim_at(integer,timestamptz)'::regprocedure,
$o$'paymentUrl', case when claimed.kind = 'pagamento' then ($o$,
$n$'paymentUrl', case when claimed.kind = 'pagamento' then coalesce(($n$,
$o$order by pay.created_at desc limit 1) end)), '[]'::jsonb)$o$,
$n$order by pay.created_at desc limit 1),
        (select oc.payment_url from private.eva_finance_open_charges(claimed.empresa_id) oc
          where oc.source_lead_id = claimed.lead_id order by oc.due_date, oc.created_at desc limit 1)) end)), '[]'::jsonb)$n$);

-- Contexto da IA: pending_payment.
select private.eva_cobranca_open_charges_patch('public.eva_venda_autonoma_context(uuid)'::regprocedure,
$o$= v_tail),$o$,
$n$= v_tail)
      or (length(v_tail) = 8 and exists (
        select 1 from private.eva_finance_open_charges(v.empresa_id) oc
          join public.eva_finance_customers cu on cu.id = oc.customer_id and cu.empresa_id = v.empresa_id
         where oc.first_payment and oc.created_at > now() - interval '10 days'
           and right(regexp_replace(coalesce(cu.phone, ''), '\D', '', 'g'), 8) = v_tail)),$n$);

-- Segunda via pelo WhatsApp. Sem linha em eva_finance_payments, payment_id vem nulo.
select private.eva_cobranca_open_charges_patch('public.eva_finance_get_open_invoice_for_whatsapp(uuid,text)'::regprocedure,
$o$select jsonb_build_object($o$,
$n$select coalesce((select jsonb_build_object($n$,
$o$limit 1;$o$,
$n$limit 1),
  (select pg_catalog.jsonb_build_object('payment_id', null, 'installment_id', oc.installment_id,
      'installment_number', oc.installment_number, 'due_date', oc.due_date, 'amount_cents', oc.amount_cents,
      'status', oc.installment_status, 'payment_url', oc.payment_url, 'reused_existing_charge', true)
    from private.eva_finance_open_charges(p_empresa_id) oc
    join public.eva_finance_customers customer on customer.id = oc.customer_id and customer.empresa_id = p_empresa_id
   where regexp_replace(coalesce(customer.phone, ''), '[^0-9]', '', 'g') <> ''
     and regexp_replace(coalesce(customer.phone, ''), '[^0-9]', '', 'g') =
         regexp_replace(coalesce(p_phone, ''), '[^0-9]', '', 'g')
   order by oc.due_date asc, oc.installment_number asc
   limit 1));$n$);

drop function private.eva_cobranca_open_charges_patch(regprocedure, text, text, text, text);

notify pgrst, 'reload schema';
commit;
