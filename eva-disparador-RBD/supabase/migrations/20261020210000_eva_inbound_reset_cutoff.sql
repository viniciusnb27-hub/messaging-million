-- Inbound routing: restore the history-reset cutoff for old campaign contacts.
--
-- Regression: 20260906201427_eva_conversation_recoverable_reset made
-- public.resolve_inbound_route skip blast contacts sent before an executed
-- conversation.history.reset of the same tenant, so a reply after a reset goes
-- to the product's receptive agent instead of an archived campaign.
-- 20260909103000_eva_device_product_routing recreated the function for product
-- routing and dropped that condition: since then an old campaign contact that
-- writes again after a reset is routed back to the campaign agent ('blast').
-- Caught by tests/sql/eva-conversation-recoverable-reset.sql.
--
-- Only the campaign-reply branch gains the cutoff; every other branch is
-- byte-for-byte unchanged. Fragment patch (same technique as 20261011032236 and
-- 20261019230050): the deployed definition is replaced only at one exact
-- fragment, and OID, owner, grants, security definer, search_path and
-- volatility are checked. An unexpected deployed definition fails closed.
-- No data is read or written, no provider is called, no external effect.
begin;

create function private.eva_inbound_reset_cutoff_patch_20261020(p_target regprocedure,p_old text,p_new text)
returns void language plpgsql set search_path='' as $$
declare b pg_catalog.pg_proc; a pg_catalog.pg_proc; d text;
begin
 select * into strict b from pg_catalog.pg_proc where oid=p_target;
 d:=pg_catalog.pg_get_functiondef(p_target);
 if length(p_old)=0 or (length(d)-length(replace(d,p_old,'')))/length(p_old)<>1 then
  raise exception 'inbound_route_definition_mismatch: %',p_target; end if;
 d:=replace(d,p_old,p_new);
 execute d;
 select * into strict a from pg_catalog.pg_proc where oid=p_target;
 if a.oid is distinct from b.oid or a.proowner is distinct from b.proowner
 or a.proacl is distinct from b.proacl or a.prosecdef is distinct from b.prosecdef
 or a.proconfig is distinct from b.proconfig or a.provolatile is distinct from b.provolatile then
  raise exception 'inbound_route_security_changed: %',p_target; end if;
end; $$;
revoke all on function private.eva_inbound_reset_cutoff_patch_20261020(regprocedure,text,text) from public,anon,authenticated,service_role;

select private.eva_inbound_reset_cutoff_patch_20261020('public.resolve_inbound_route(uuid,text)',
$old$and regexp_replace(contact.phone,'\D','','g')=canonical_phone order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;$old$,
$new$and regexp_replace(contact.phone,'\D','','g')=canonical_phone and not exists(select 1 from public.eva_commands reset_command where reset_command.empresa_id=campaign.empresa_id and reset_command.command_type='conversation.history.reset' and reset_command.status='EXECUTED' and coalesce(contact.sent_at,contact.last_attempt_at,'-infinity'::timestamptz)<=reset_command.created_at) order by contact.sent_at desc nulls last,contact.last_attempt_at desc nulls last limit 1;$new$);

drop function private.eva_inbound_reset_cutoff_patch_20261020(regprocedure,text,text);

commit;
