-- eva_auditoria_banco_hardening_20261023: correções da auditoria do banco (23/10), antes do
-- lançamento MobiMedical. Só aditivo/compensatório; nenhum dado de cliente muda.
--
-- * A1 (public.devices): prod já nega SELECT das colunas de credencial ao authenticated desde
--   20260811201314 (conferido em 23/10 por has_column_privilege). Aqui o REVOKE é reafirmado
--   para anon e authenticated, coluna a coluna, para que nenhuma migration futura com GRANT
--   SELECT de tabela inteira volte a expor os tokens sem quebrar o pgTAP. As credenciais vivem
--   em private.device_credentials e só saem por public.get_device_credentials_for_service
--   (service_role). As telas de chips leem só a projeção segura (id, nome, número, status...).
-- * B4: search_path fixo nas funções INVOKER que estavam sem ele. Os corpos usam só funções
--   do pg_catalog, então search_path vazio não muda o resultado.
--   O bucket agent-media continua público de propósito: WizardStep4 grava a mídia do agente
--   com getPublicUrl e o WhatsApp baixa a mídia por essa URL (ver 20261020100200).
-- * M1: academy_app (login do app Next.js do Academy, fora do repo) ganha validade de 30 dias.
--   A senha não muda aqui e não vai para migration; a rotação está em
--   docs/empresa/seguranca-e-lgpd.md (seção 7). As policies academy_app_* com USING (true)
--   valem só para esse papel e são o caminho de acesso do app; ficam até a integração do Academy.

revoke select (
  api_url,
  api_token,
  admin_token,
  instance_token,
  evolution_api_url,
  evolution_api_key
) on table public.devices from anon, authenticated;

alter function private.eva_automind_error_code(text) set search_path = '';
alter function private.eva_warmup_ramp(integer, integer) set search_path = '';

do $$
begin
  if to_regprocedure('gestor_private.prevent_mutation()') is not null then
    execute 'alter function gestor_private.prevent_mutation() set search_path = ''''';
  end if;

  -- O papel só existe em produção. Renovar a validade é parte da rotação, nunca automático.
  if exists (select 1 from pg_roles where rolname = 'academy_app') then
    execute 'alter role academy_app valid until ''2026-11-22 23:59:59+00''';
  end if;
end;
$$;
