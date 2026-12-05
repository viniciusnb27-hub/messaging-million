-- Leitura incremental dos envios (e-mail de marketing e WhatsApp do disparo) para o job da VPS
-- (eva-contato-sync-job.mjs) gravar o registro de contato no Cofre (eva_base.contato_registro).
-- Só leitura, só service_role. Nada é enviado nem alterado por esta migration.
--
-- Cursor por (enviado_em, origem_id): o job pede os envios depois do último par já gravado.
-- Um envio é uma linha; a chave de idempotência é origem_id ('email:<outbox>' / 'whatsapp:<contato>').
-- SECURITY INVOKER: o service_role já lê estas tabelas; sem DEFINER.

create or replace function public.eva_contato_registro_pull(
  p_after_enviado_em timestamptz default null,
  p_after_origem_id text default null,
  p_limit integer default 500
)
returns table (
  origem_id text,
  canal text,
  destino text,
  cnpj text,
  campanha text,
  enviado_em timestamptz,
  resultado text
)
language sql
stable
set search_path = ''
as $$
  with envios as (
    select
      'email:' || o.id::text as origem_id,
      'email'::text as canal,
      o.recipient_email as destino,
      null::text as cnpj,
      c.name as campanha,
      o.accepted_at as enviado_em,
      o.status as resultado
    from public.email_delivery_outbox o
    left join public.email_campaigns c on c.id = o.campaign_id
    where o.category = 'marketing'
      and o.accepted_at is not null
      and o.status in ('accepted', 'delivered', 'bounced', 'complained')
      and (p_after_enviado_em is null or o.accepted_at >= p_after_enviado_em)
    union all
    select
      'whatsapp:' || b.id::text,
      'whatsapp',
      b.phone,
      nullif(regexp_replace(coalesce(to_jsonb(b)->>'cnpj_digits', ''), '[^0-9]', '', 'g'), ''),
      k.name,
      b.sent_at,
      b.status::text
    from public.blast_contacts b
    left join public.blast_campaigns k on k.id = b.campaign_id
    where b.status = 'sent'
      and b.sent_at is not null
      and (p_after_enviado_em is null or b.sent_at >= p_after_enviado_em)
  )
  select e.origem_id, e.canal, e.destino, e.cnpj, e.campanha, e.enviado_em, e.resultado
  from envios e
  where p_after_enviado_em is null
    or e.enviado_em > p_after_enviado_em
    or (e.enviado_em = p_after_enviado_em and e.origem_id > coalesce(p_after_origem_id, ''))
  order by e.enviado_em, e.origem_id
  limit greatest(1, least(coalesce(p_limit, 500), 2000))
$$;

revoke all on function public.eva_contato_registro_pull(timestamptz, text, integer)
  from public, anon, authenticated;
grant execute on function public.eva_contato_registro_pull(timestamptz, text, integer)
  to service_role;
