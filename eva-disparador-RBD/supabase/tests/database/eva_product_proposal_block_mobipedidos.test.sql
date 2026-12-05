-- Bloqueio da proposta genérica para MOBIPEDIDOS (E2b). Dados sintéticos, desfeitos no fim.
-- Usa tabela temporária com o gatilho real: a checagem nova vem antes de qualquer consulta
-- a cliente ou tenant, então o teste roda igual no banco completo e no harness.
begin;
create extension if not exists pgtap with schema extensions;
select plan(1);

create temporary table proposal_probe (
  id uuid primary key default gen_random_uuid(), empresa_id uuid not null, product_id uuid not null,
  customer_id uuid not null, product_tenant_id uuid, status text not null default 'DRAFT',
  version integer not null default 1, updated_at timestamptz not null default now());
create trigger proposal_probe_guard before insert or update on proposal_probe
  for each row execute function private.eva_product_proposals_guard();

create or replace function pg_temp.expect_error(p_sql text, p_code text) returns void
language plpgsql as $$
declare v_message text;
begin
  begin
    execute p_sql;
  exception when others then
    get stacked diagnostics v_message = message_text;
    if v_message is distinct from p_code then
      raise exception 'ASSERTION FAILED: expected %, got "%" for: %', p_code, v_message, p_sql;
    end if;
    return;
  end;
  raise exception 'ASSERTION FAILED: expected % but the statement succeeded: %', p_code, p_sql;
end; $$;

do $$
declare
  v_emp constant uuid := 'b8000000-0000-4000-8000-000000000001';
  v_cus constant uuid := 'b8000000-0000-4000-8000-000000000002';
  v_mp uuid;
  v_old uuid := gen_random_uuid();
begin
  insert into public.eva_products (code, name) values ('MOBIPEDIDOS', 'MobiPedidos')
    on conflict (code) do nothing;
  select id into v_mp from public.eva_products where code = 'MOBIPEDIDOS';

  -- Novo rascunho para MOBIPEDIDOS: recusado.
  perform pg_temp.expect_error(format(
    'insert into proposal_probe (empresa_id, product_id, customer_id) values (%L, %L, %L)',
    v_emp, v_mp, v_cus), 'eva_product_proposal_use_sale_link');

  -- Proposta antiga de MOBIPEDIDOS (criada antes do bloqueio): não envia.
  alter table proposal_probe disable trigger proposal_probe_guard;
  insert into proposal_probe (id, empresa_id, product_id, customer_id) values (v_old, v_emp, v_mp, v_cus);
  alter table proposal_probe enable trigger proposal_probe_guard;
  perform pg_temp.expect_error(format(
    'update proposal_probe set status = %L where id = %L', 'SENT', v_old),
    'eva_product_proposal_use_sale_link');
end;
$$;

select pass('proposta genérica: MOBIPEDIDOS bloqueado na criação e no envio');
select * from finish();
rollback;
