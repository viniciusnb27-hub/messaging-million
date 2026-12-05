# EVA V11 local database gate

This directory is executed against a disposable local Supabase instance in CI.

The V11 gate deliberately uses `supabase db reset --local --no-seed` so migrations must not depend on production business rows. Production-only authorities that are missing from the historical `main` migration chain are reconstructed only with fail-closed, idempotent compatibility DDL.

Current safety expectations:

- no production project ref or production access token;
- no deploy or linked database commands;
- Mobi organizational seed skips unless every stable identity resolves exactly once;
- EVA Finance fallback uses existing production authorities as the source of truth and enables RLS without creating new browser policies;
- external effects default to disabled and the internal predicate is not directly executable by browser/service roles;
- blast pgTAP explicitly allowlists only its fixture tenant inside the test transaction; rollback restores the disabled default;
- blast operational compatibility mirrors production send windows, São Paulo timezone, weekdays and warmup defaults instead of weakening the claim predicate;
- `blast_send_window_open` mirrors the production ISO-weekday/semi-open-window predicate, fails closed on invalid timezone, and is executable only by `service_role`/database owner;
- the blast claim fixture uses UTC with all weekdays and an all-day window inside its transaction so CI clock time cannot suppress a due test contact;
- operational reporting tests pin their fixed July 2026 fixture window instead of depending on the current month;
- pgTAP must pass before DB6-DB9 are materialized.

Validation target before DB6 materialization: all migrations through DB5 apply on `db reset --local --no-seed` and all database pgTAP files pass on the same disposable instance.
