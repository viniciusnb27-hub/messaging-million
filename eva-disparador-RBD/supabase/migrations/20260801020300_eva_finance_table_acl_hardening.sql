-- Defense in depth for the EVA Finance data plane.
-- RLS remains the primary tenant boundary; these revocations also prevent the
-- anonymous role from reaching any finance relation or sequence.
do $hardening$
declare
  relation_record record;
begin
  for relation_record in
    select namespace.nspname, relation.relname, relation.relkind
      from pg_class relation
      join pg_namespace namespace on namespace.oid = relation.relnamespace
     where namespace.nspname in ('public', 'private')
       and relation.relname like 'eva_finance_%'
       and relation.relkind in ('r', 'p', 'v', 'm', 'S')
  loop
    if relation_record.relkind = 'S' then
      execute format(
        'revoke all privileges on sequence %I.%I from anon, public',
        relation_record.nspname,
        relation_record.relname
      );
    else
      execute format(
        'revoke all privileges on table %I.%I from anon, public',
        relation_record.nspname,
        relation_record.relname
      );
    end if;
  end loop;
end
$hardening$;

do $verify$
declare
  anonymous_relations integer;
begin
  select count(*) into anonymous_relations
    from pg_class relation
    join pg_namespace namespace on namespace.oid = relation.relnamespace
   where namespace.nspname in ('public', 'private')
     and relation.relname like 'eva_finance_%'
     and (
       (
         relation.relkind in ('r', 'p', 'v', 'm')
         and (
           has_table_privilege('anon', relation.oid, 'select')
           or has_table_privilege('anon', relation.oid, 'insert')
           or has_table_privilege('anon', relation.oid, 'update')
           or has_table_privilege('anon', relation.oid, 'delete')
           or has_table_privilege('anon', relation.oid, 'truncate')
           or has_table_privilege('anon', relation.oid, 'references')
           or has_table_privilege('anon', relation.oid, 'trigger')
         )
       )
       or (
         relation.relkind = 'S'
         and (
           has_sequence_privilege('anon', relation.oid, 'usage')
           or has_sequence_privilege('anon', relation.oid, 'select')
           or has_sequence_privilege('anon', relation.oid, 'update')
         )
       )
     );

  if anonymous_relations <> 0 then
    raise exception
      'Finance table ACL hardening failed: % relations remain available to anon',
      anonymous_relations;
  end if;
end
$verify$;
