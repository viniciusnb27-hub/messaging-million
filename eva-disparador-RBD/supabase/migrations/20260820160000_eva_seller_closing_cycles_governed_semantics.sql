-- Canonical seller closing cycles are governed Finance V11 controls.  They
-- record the approved cadence only: no instruction, payable, settlement, or
-- external provider effect can be created by this migration.
begin;

alter function private.eva_finance_validate_governed_semantics(jsonb)
  rename to eva_finance_validate_governed_semantics_base;

create function private.eva_finance_validate_governed_semantics(p_payload jsonb)
returns void
language plpgsql
immutable
security definer
set search_path=pg_catalog,public,private
as $$
declare
  v_metadata jsonb:=coalesce(p_payload->'metadata','{}'::jsonb);
  v_definition jsonb:=coalesce(v_metadata->'definition','{}'::jsonb);
  v_key text:=v_metadata->>'semanticKey';
  v_class text:=v_metadata->>'classification';
  v_status text:=v_metadata->>'status';
begin
  if v_key<>'SELLER_CLOSING_CYCLES' then
    perform private.eva_finance_validate_governed_semantics_base(p_payload);
    return;
  end if;

  if p_payload->>'amountCents' is not null
     or coalesce((v_metadata->>'externalEffects')::boolean,true) then
    raise exception 'Governed finance semantics are internal controls only' using errcode='22023';
  end if;
  if nullif(trim(coalesce(v_metadata->>'sourceRef','')),'') is null
     or coalesce((v_metadata->>'version')::integer,0)<1 then
    raise exception 'Governed finance semantic source and version are required' using errcode='22023';
  end if;

  if v_class<>'SELLER_REMUNERATION_CLOSING_POLICY'
     or v_status<>'INTERNAL_PREPARATION_ONLY'
     or v_definition#>>'{pj,cycle}'<>'MONDAY_TO_SUNDAY'
     or v_definition#>>'{pj,closeDay}'<>'MONDAY'
     or v_definition#>>'{pj,payDay}'<>'WEDNESDAY'
     or v_definition#>>'{clt,cycle}'<>'MONTHLY'
     or v_definition#>>'{clt,closeDay}'<>'MONTH_END'
     or v_definition#>>'{clt,payDay}'<>'FIFTH_BUSINESS_DAY'
     or coalesce((v_definition->>'paymentInstructionCreationAllowed')::boolean,true) is not false
     or coalesce((v_definition->>'externalSettlementAllowed')::boolean,true) is not false then
    raise exception 'Invalid seller closing-cycle governed definition' using errcode='22023';
  end if;
end;
$$;
revoke all on function private.eva_finance_validate_governed_semantics(jsonb) from public,anon,authenticated;

commit;
