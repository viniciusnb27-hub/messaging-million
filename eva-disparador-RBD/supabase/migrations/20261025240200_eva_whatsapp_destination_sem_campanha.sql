-- eva_whatsapp_destination_sem_campanha_20261025: envio de WhatsApp sem campanha (follow-up
-- por template e régua de cobrança, source "followup") passa pelo guarda de destino sem
-- campaign_id, e a função devolvia false logo na primeira linha. Com isso o motor de follow-up
-- (#769) e a régua (#774) nunca enviavam, mesmo com o WhatsApp da empresa todo liberado
-- (achado na validação com o seed da homologação: whatsapp_destination_not_allowed).
-- Agora, sem campanha, o destino só é aceito quando o dono ligou o disparo global da empresa
-- (controle whatsapp em "enabled" com global_allowed, política global ligada e empresa ativa:
-- private.eva_whatsapp_global_dispatch_enabled). A allowlist por destino continua sendo só de
-- campanha; com campanha, nada muda.
create or replace function private.eva_whatsapp_destination_allowed_internal(
  p_empresa_id uuid, p_campaign_id uuid, p_destination text
) returns boolean language plpgsql stable security definer
set search_path = pg_catalog, public, private as $$
declare v_mode text; v_hash text;
begin
  if p_empresa_id is null then return false; end if;
  begin v_hash := private.eva_whatsapp_destination_hash(p_destination);
  exception when others then return false; end;
  if v_hash is null then return false; end if;
  -- Sem campanha (follow-up, régua de cobrança): só com o disparo global da empresa ligado
  -- pelo dono. A allowlist por destino é sempre de uma campanha.
  if p_campaign_id is null then
    return private.eva_whatsapp_global_dispatch_enabled(p_empresa_id);
  end if;
  if not exists(select 1 from public.blast_campaigns
    where id=p_campaign_id and empresa_id=p_empresa_id) then return false; end if;
  select mode into v_mode from private.eva_external_effect_controls where effect='whatsapp';
  if private.eva_whatsapp_global_dispatch_enabled(p_empresa_id) then return true; end if;
  if v_mode is distinct from 'allowlist'
    or private.eva_external_effect_allowed_internal('whatsapp',p_empresa_id) is distinct from true
  then return false; end if;
  return exists(select 1 from private.eva_whatsapp_destination_allowlist destination
    where destination.empresa_id=p_empresa_id and destination.campaign_id=p_campaign_id
      and destination.destination_hash=v_hash and destination.active
      and destination.expires_at>now() and destination.used_attempts<destination.max_attempts);
end $$;
revoke all on function private.eva_whatsapp_destination_allowed_internal(uuid,uuid,text)
  from public, anon, authenticated, service_role;
