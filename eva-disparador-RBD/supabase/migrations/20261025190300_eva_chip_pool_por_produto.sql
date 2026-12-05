-- eva_chip_pool_por_produto_20261025: dentro de cada empresa o grupo de chips é por produto.
--
-- Decisão do dono (20/10): "Cruzeiro do Sul é outra empresa na Eva (separação por
-- empresa_id, que já existe); dentro de cada empresa o pool é por produto." O roteador de
-- chips (20261023130300, 20261024050000, 20261025120100) junta todo chip atribuído à empresa:
-- com a flag ligada, um chip da FreeMobi poderia assumir a conversa, a resposta ou o OTP
-- da MobiMedical da mesma empresa.
--
-- O produto do chip é o de public.device_empresa_assignments.product_key (o mesmo do disparo,
-- eva_set_device_product, 20260909103000). Chip sem produto forma o grupo "sem produto" da
-- empresa; ele não troca com chip que tem produto.
--
-- Com a flag 'eva.chips_roteador' LIGADA para a empresa (continua DESLIGADA):
--   1. private.eva_chip_router_same_pool: dois chips só são do mesmo grupo se, além de serem
--      da empresa, tiverem o mesmo produto. Vale para tudo que já usa essa conferência: busca
--      dos jobs, reserva do escopo de resposta, política de texto contínuo, resposta de
--      campanha e verificação do OTP depois de entrega incerta.
--   2. private.eva_chip_router_candidates: só oferece chips do produto do chip de referência
--      (o preferido; sem preferido, o excluído, que é o chip que caiu). Sem referência, a
--      empresa toda, como antes (só quem pergunta "existe algum chip saudável?").
--   3. private.eva_chip_router_otp_device: o chip da conversa do paciente e o chip saudável
--      fora da cota de OTP têm de ser do produto do chip configurado do portal.
--
-- Com a flag desligada nada muda: same_pool continua sendo "o mesmo chip" e o OTP sai do chip
-- configurado. Antes de ligar a flag numa empresa, confira que todos os chips do produto têm
-- product_key (select device_id, product_key from public.device_empresa_assignments where
-- empresa_id = <empresa> and released_at is null).
-- Não toca provedor, segredo, dados nem Edge Function.

create or replace function private.eva_chip_device_product(p_empresa_id uuid, p_device_id uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select a.product_key
    from public.device_empresa_assignments a
   where a.device_id = p_device_id and a.empresa_id = p_empresa_id and a.released_at is null
   order by a.assigned_at desc nulls last
   limit 1;
$$;
revoke all on function private.eva_chip_device_product(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_device_product(uuid, uuid) to service_role;

create or replace function private.eva_chip_router_same_pool(p_empresa_id uuid, p_device_a uuid, p_device_b uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select p_device_a = p_device_b
    or (p_device_a is not null and p_device_b is not null and p_empresa_id is not null
        and private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador')
        and exists (select 1 from public.device_empresa_assignments a
                     where a.device_id = p_device_a and a.empresa_id = p_empresa_id and a.released_at is null)
        and exists (select 1 from public.device_empresa_assignments b
                     where b.device_id = p_device_b and b.empresa_id = p_empresa_id and b.released_at is null)
        and private.eva_chip_device_product(p_empresa_id, p_device_a)
            is not distinct from private.eva_chip_device_product(p_empresa_id, p_device_b));
$$;
revoke all on function private.eva_chip_router_same_pool(uuid, uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_same_pool(uuid, uuid, uuid) to service_role;

create or replace function private.eva_chip_router_candidates(
  p_empresa_id uuid, p_kind text, p_preferred uuid default null, p_exclude uuid default null,
  p_provider text default null)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  with reference as (
    select coalesce(p_preferred, p_exclude) as device_id,
           private.eva_chip_device_product(p_empresa_id, coalesce(p_preferred, p_exclude)) as product_key
  )
  select d.id
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
   cross join reference
   where (p_exclude is null or d.id <> p_exclude)
     and (p_provider is null or d.provider = p_provider)
     and (reference.device_id is null or a.product_key is not distinct from reference.product_key)
     and private.eva_chip_router_device_ok(p_empresa_id, d.id, p_kind)
   order by (d.id = p_preferred) desc nulls last,
            coalesce(d.failure_streak, 0),
            (private.eva_chip_pool_effective_stage(d.id, p_empresa_id) = 'ativo') desc,
            d.health_score desc nulls last,
            d.id;
$$;
revoke all on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) from public, anon, authenticated;
grant execute on function private.eva_chip_router_candidates(uuid, text, uuid, uuid, text) to service_role;

create or replace function private.eva_chip_router_otp_device(p_empresa_id uuid, p_configured uuid)
returns uuid
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_device uuid;
  v_key text;
  v_product text;
begin
  if p_empresa_id is null or not private.eva_chips_flag(p_empresa_id, 'eva.chips_roteador') then
    return p_configured;
  end if;
  v_product := private.eva_chip_device_product(p_empresa_id, p_configured);
  -- (0) Chip da conversa do paciente, quando o pedido trouxe o telefone.
  v_key := private.eva_customer_conversation_key(
    nullif(current_setting('eva.chip_router_otp_phone', true), ''));
  if v_key is not null then
    select c.device_id into v_device
      from public.conversations c
      join public.devices d on d.id = c.device_id and d.provider = 'uazapi'
     where c.empresa_id = p_empresa_id
       and private.eva_customer_conversation_key(c.contact_number) = v_key
       and c.archived_at is null
       and c.merged_into_conversation_id is null
     order by c.last_message_at desc nulls last, c.id
     limit 1;
    if v_device is not null
       and private.eva_chip_device_product(p_empresa_id, v_device) is not distinct from v_product
       and private.eva_chip_router_device_ok(p_empresa_id, v_device, 'otp') then
      return v_device;
    end if;
    v_device := null;
  end if;
  -- (a) Dentro da cota de OTP do grupo do produto; o chip configurado primeiro.
  select candidate into v_device
    from private.eva_chip_router_candidates(p_empresa_id, 'otp', p_configured, null, 'uazapi') candidate
   limit 1;
  if v_device is not null then
    return v_device;
  end if;
  -- (b) Cota de OTP esgotada em todos: o código sai mesmo assim por um chip saudável do produto.
  select d.id into v_device
    from public.devices d
    join public.device_empresa_assignments a
      on a.device_id = d.id and a.empresa_id = p_empresa_id and a.released_at is null
   where d.provider = 'uazapi'
     and d.status = 'connected'
     and (d.circuit_open_until is null or d.circuit_open_until <= now())
     and a.product_key is not distinct from v_product
     and private.eva_chip_pool_effective_stage(d.id, p_empresa_id) in ('rampa', 'ativo')
   order by (d.id = p_configured) desc nulls last,
            coalesce(d.failure_streak, 0),
            (private.eva_chip_pool_effective_stage(d.id, p_empresa_id) = 'ativo') desc,
            d.health_score desc nulls last,
            d.id
   limit 1;
  -- (c) Nenhum chip saudável: o configurado, exatamente como com a flag desligada.
  return coalesce(v_device, p_configured);
end;
$$;
revoke all on function private.eva_chip_router_otp_device(uuid, uuid) from public, anon, authenticated;
grant execute on function private.eva_chip_router_otp_device(uuid, uuid) to service_role;
