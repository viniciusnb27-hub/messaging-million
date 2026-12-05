# EVA external-effect authority provenance

The V11 DB5 compatibility block restores a production authority that the historical local migration chain does not reconstruct.

Source of truth was inspected read-only on production project `cuzhggjtfamlhdvbzafj`:

- `private.eva_external_effect_controls`
- `private.eva_external_effect_empresa_allowlist`
- `private.eva_external_effect_allowed_internal(text, uuid)`

Safety contract:

1. Valid effects are only `whatsapp`, `email`, `erp`, and `salvy`.
2. Local compatibility defaults all effects to `mode='disabled'` and `global_allowed=false`.
3. `INSERT ... ON CONFLICT DO NOTHING` never overwrites production control state.
4. The internal predicate returns false for inactive/unknown tenants.
5. `allowlist` mode requires an explicit `(effect, empresa_id)` row.
6. Direct EXECUTE remains revoked from `public`, `anon`, `authenticated`, and `service_role`; server-owned SECURITY DEFINER authorities call it internally.
7. This compatibility code does not enable outbound messages or any other external effect.
