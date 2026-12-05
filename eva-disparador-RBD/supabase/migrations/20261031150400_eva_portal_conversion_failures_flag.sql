-- Pré-cadastro do portal (Trem 42, frente 5): contagem de falhas do gatilho registration.completed
-- e a flag do handoff para WhatsApp (frente 2 usa).
--
-- 1. private.eva_portal_conversion_failures: uma linha por falha do gatilho
--    private.eva_portal_registration_completed_on_link (20261031150100). Guarda só o sqlstate e a
--    hora, sem dado pessoal. Sem nenhum GRANT; só o próprio gatilho (DEFINER) escreve. Não há
--    retenção automática: a contagem é para alerta/diagnóstico do dono.
-- 2. eva.portal_handoff_whatsapp: flag desligada. Nada envia WhatsApp até o dono ligar.
--
-- Só aditivo. Nenhum provedor, mensagem, cobrança ou segredo.
begin;

create table if not exists private.eva_portal_conversion_failures (
  id uuid primary key default gen_random_uuid(),
  sqlstate text not null check (sqlstate ~ '^[0-9A-Z]{5}$'),
  created_at timestamptz not null default clock_timestamp()
);
create index if not exists eva_portal_conversion_failures_created_idx
  on private.eva_portal_conversion_failures (created_at);
alter table private.eva_portal_conversion_failures enable row level security;
drop policy if exists eva_portal_conversion_failures_no_direct_access on private.eva_portal_conversion_failures;
create policy eva_portal_conversion_failures_no_direct_access on private.eva_portal_conversion_failures
  as restrictive for all to public using (false) with check (false);
revoke all on private.eva_portal_conversion_failures from public, anon, authenticated, service_role;

-- dono: Ederson
insert into private.eva_feature_flag_defaults(flag_key, enabled, config)
values ('eva.portal_handoff_whatsapp', false,
  '{"note":"Desligado. Ligar exige autorização do dono (envio de WhatsApp)."}'::jsonb)
on conflict (flag_key) do nothing;

commit;
