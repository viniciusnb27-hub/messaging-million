-- Frente B do contrato eva_base: opt-outs da EVA lidos pelo job da VPS em modo pull.
-- Aditiva. SECURITY INVOKER: só service_role executa (RLS ignorada pelo papel, sem grant a
-- anon/authenticated). Devolve só opt-outs ATIVOS, em ordem estável (ocorrido_em, chave), para
-- cursor incremental. Hash igual ao da EVA: sha256 do e-mail em lower(btrim) e do telefone
-- canônico (mesma regra de supabase/functions/_shared/phone.ts).

create or replace function public.eva_cofre_supressoes_since(
  p_after_ts timestamptz default '-infinity',
  p_after_key text default '',
  p_limit integer default 1000
)
returns table (
  chave text,
  ocorrido_em timestamptz,
  origem text,
  canal text,
  cnpj text,
  email text,
  destination_hash text,
  motivo text
)
language sql
stable
security invoker
set search_path = public, pg_temp
as $$
  with canon as (
    select
      s.id::text as sid,
      s.created_at,
      case s.channel when 'phone' then 'ligacao' when 'all' then 'todos' else s.channel end as canal,
      s.cnpj_digits,
      s.destination_hash,
      s.reason,
      s.lead_id,
      lower(btrim(l.primary_email)) as lead_email,
      regexp_replace(coalesce(l.contact_number, ''), '@.*$|\D', '', 'g') as lead_digits
    from public.crm_contact_suppressions s
    left join public.crm_leads l on l.id = s.lead_id
    where s.active
  ),
  crm as (
    select
      'crm:' || c.sid as chave, c.created_at as ocorrido_em, 'eva_crm'::text as origem, c.canal,
      c.cnpj_digits as cnpj,
      case when c.canal in ('email', 'todos') and c.lead_email like '%@%' then c.lead_email end as email,
      coalesce(
        c.destination_hash,
        case
          when c.canal in ('email', 'todos') and c.lead_email like '%@%'
            then encode(sha256(convert_to(c.lead_email, 'UTF8')), 'hex')
          when c.canal in ('whatsapp', 'sms', 'ligacao', 'todos') and length(c.lead_digits) >= 10
            then encode(sha256(convert_to(private.eva_br_mobile_ninth_digit(c.lead_digits), 'UTF8')), 'hex')
        end
      ) as destination_hash,
      c.reason as motivo
    from canon c
  ),
  es as (
    select 'email_suppressions:' || e.id::text, e.created_at, 'eva_email'::text, 'email'::text,
      null::text, e.email, encode(sha256(convert_to(e.email, 'UTF8')), 'hex'), e.reason
    from public.email_suppressions e
  ),
  esub as (
    select 'email_subscriptions:' || e.id::text, coalesce(e.unsubscribed_at, e.updated_at),
      'eva_email'::text, 'email'::text, null::text, e.email,
      encode(sha256(convert_to(e.email, 'UTF8')), 'hex'), 'unsubscribe'::text
    from public.email_subscriptions e
    where e.status in ('unsubscribed', 'suppressed')
  ),
  todos as (
    select * from crm union all select * from es union all select * from esub
  )
  select t.chave, t.ocorrido_em, t.origem, t.canal, t.cnpj, t.email, t.destination_hash, t.motivo
  from todos t
  where (t.ocorrido_em, t.chave) > (p_after_ts, p_after_key)
  order by t.ocorrido_em, t.chave
  limit least(greatest(coalesce(p_limit, 1000), 1), 5000);
$$;

revoke all on function public.eva_cofre_supressoes_since(timestamptz, text, integer)
  from public, anon, authenticated;
grant execute on function public.eva_cofre_supressoes_since(timestamptz, text, integer)
  to service_role;
