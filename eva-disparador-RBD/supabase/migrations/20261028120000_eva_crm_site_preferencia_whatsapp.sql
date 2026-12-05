-- LGPD (26/10/2026): lead do site MobiMedical guarda a preferência de WhatsApp que o site mandou.
--
-- O site (crm-inbound-lead, source 'site_mobimedical') manda preferences.whatsapp = 'unknown'
-- quando o visitante NÃO marca o opcional "Aceito receber contato pelo WhatsApp" e 'opted_in'
-- só quando marca. Mesmo assim o lead ficava opted_in:
--   1. o gatilho do lead (private.eva_default_campaign_consent_for_lead) grava opted_in com o
--      atestado do operador (operator_attestation_eva_ingress_20260907) assim que o lead nasce
--      com telefone;
--   2. a Edge Function grava em seguida a preferência do site ('unknown'), mas o gatilho de
--      precedência (private.eva_enforce_campaign_consent_precedence, versão de 20261026430100)
--      troca toda preferência que não é opt-out, não tem evidência e não é da captação por
--      opted_in / consent / atestado do operador. O 'unknown' do site virava opted_in.
--
-- Agora, no gatilho de precedência, a preferência gravada com source 'site_mobimedical' fica como
-- veio ('unknown' continua 'unknown', 'opted_in' continua 'opted_in', com a fonte do site), com
-- duas proteções:
--   * opt-out e supressão continuam com precedência total (as regras de cima não mudam);
--   * um 'unknown' do site (caixa opcional desmarcada) não apaga um opted_in real que o lead já
--     tinha por outra fonte (evidência, captação, conversa); só substitui o atestado automático.
-- Para as demais fontes nada muda: evidência preservada, captação nasce unknown, demais leads com o
-- atestado do operador (decisão de negócio de 07/09, pendente no PR #838).
--
-- Não corrige os leads já gravados (proposta de correção no PR, não executada aqui).
-- Não toca provedor, flag, segredo nem Edge Function.

-- SECURITY DEFINER (justificativa): mesmo gatilho de 20261026430100, que lê crm_leads e
-- crm_contact_suppressions dentro do gatilho de crm_contact_preferences; REVOKE de todos os papéis;
-- search_path fixo.

begin;

create or replace function private.eva_enforce_campaign_consent_precedence()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, private
as $$
declare
  v_destination_hash text;
  v_routing_source text;
begin
  if tg_op = 'UPDATE' and old.preference = 'opted_out' and new.preference <> 'opted_out' then
    new.preference := old.preference;
    new.legal_basis := old.legal_basis;
    new.source := old.source;
    new.captured_at := old.captured_at;
    return new;
  end if;

  if new.channel = 'whatsapp' then
    begin
      select private.eva_whatsapp_destination_hash(lead.contact_number)
        into v_destination_hash
      from public.crm_leads lead
      where lead.id = new.lead_id
        and lead.empresa_id = new.empresa_id;
    exception when sqlstate '22023' then
      v_destination_hash := null;
    end;
  end if;

  if exists (
    select 1
    from public.crm_contact_suppressions suppression
    where suppression.empresa_id = new.empresa_id
      and suppression.active
      and suppression.channel in ('all', new.channel)
      and (
        suppression.lead_id = new.lead_id
        or (
          new.channel = 'whatsapp'
          and v_destination_hash is not null
          and suppression.destination_hash = v_destination_hash
        )
      )
  ) then
    new.preference := 'opted_out';
    return new;
  end if;

  if new.preference = 'opted_out' then
    return new;
  end if;

  -- Consentimento com evidência da fonte: nada é reescrito.
  if new.preference = 'opted_in' and coalesce(new.evidence, '{}'::jsonb) <> '{}'::jsonb then
    new.captured_at := coalesce(new.captured_at, now());
    return new;
  end if;

  -- Site MobiMedical: vale o que o site mandou (caixa opcional do WhatsApp marcada ou não).
  if new.source = 'site_mobimedical' then
    if tg_op = 'UPDATE'
       and new.preference = 'unknown'
       and old.preference = 'opted_in'
       and old.source is distinct from 'operator_attestation_eva_ingress_20260907'
       and old.source is distinct from 'site_mobimedical' then
      -- Caixa desmarcada não revoga um consentimento real dado antes por outra fonte.
      new.preference := old.preference;
      new.legal_basis := old.legal_basis;
      new.source := old.source;
      new.captured_at := old.captured_at;
      new.evidence := old.evidence;
      return new;
    end if;
    if tg_op = 'INSERT' then
      new.captured_at := coalesce(new.captured_at, now());
    elsif new.preference is distinct from old.preference
       or new.source is distinct from old.source then
      new.captured_at := now();
    end if;
    return new;
  end if;

  -- Lead da captação sem consentimento comprovado nasce unknown: o atestado do operador
  -- não vale para quem a Eva acabou de captar.
  select lead.routing_source into v_routing_source
  from public.crm_leads lead
  where lead.id = new.lead_id and lead.empresa_id = new.empresa_id;
  if v_routing_source = 'eva_captacao' then
    return new;
  end if;

  new.preference := 'opted_in';
  new.legal_basis := 'consent';
  new.source := 'operator_attestation_eva_ingress_20260907';
  new.captured_at := coalesce(new.captured_at, now());
  return new;
end;
$$;
revoke all on function private.eva_enforce_campaign_consent_precedence()
  from public, anon, authenticated, service_role;

notify pgrst, 'reload schema';
commit;
