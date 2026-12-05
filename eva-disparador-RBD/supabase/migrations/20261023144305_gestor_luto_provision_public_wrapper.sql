-- GestorFlow (schema gestor) — portado de products/super-gestor/supabase/migrations/202610190010_luto_provision_public_wrapper.sql
-- Portabilidade: docs/eva-unification/gestorflow-portabilidade.md
set search_path = gestor, gestor_private, extensions;

begin;

-- Frente L14 (Luto Cruzeiro do Sul): criação da empresa pela linha de comando.
--
-- tools/provision/src/cli.ts chamava o RPC provision_yatta_tenant, mas a
-- função só existe no schema gestor_private, que a API (PostgREST) não mostra: o comando
-- `tenant:provision` falhava para a Luto e para o Celomar.
--
-- gestor.command_provision_tenant é a porta pública da provisão:
--   * só service_role executa (public, anon e authenticated sem EXECUTE);
--   * com JWT, o papel precisa ser service_role (defesa extra caso alguém
--     conceda EXECUTE por engano no futuro);
--   * sem JWT (conexão direta como postgres, por exemplo no SQL do painel),
--     segue valendo só o privilégio de EXECUTE;
--   * repassa a configuração do tenant sem mudar nada para
--     gestor_private.provision_yatta_tenant (202609200018 + search_path da 202610170005),
--     que continua idempotente e é a única que grava.
-- gestor_private.provision_yatta_tenant não muda e continua só do service_role.

create or replace function gestor.command_provision_tenant(input_config jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_role text := nullif(coalesce(auth.role(), ''), '');
begin
  if v_role is not null and v_role <> 'service_role' then
    raise exception 'Provisioning permission required' using errcode = '42501';
  end if;

  if input_config is null or jsonb_typeof(input_config) <> 'object' then
    raise exception 'input_config must be an object' using errcode = '22023';
  end if;

  return gestor_private.provision_yatta_tenant(input_config);
end;
$$;

comment on function gestor.command_provision_tenant(jsonb) is
  'Provisão idempotente do tenant (tools/provision tenant:provision). Só service_role. '
  'Repassa para gestor_private.provision_yatta_tenant.';

revoke all on function gestor.command_provision_tenant(jsonb) from public, anon, authenticated;
grant execute on function gestor.command_provision_tenant(jsonb) to service_role;

commit;

reset search_path;
