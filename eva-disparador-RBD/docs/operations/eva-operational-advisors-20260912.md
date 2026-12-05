# EVA receipt security-advisor evidence — 2026-09-12

State: `LOCAL_ISOLATED_DOCKER_BOUNDED_PASS`; this is not a production or full-schema certification.

## Target and method

- Target: isolated Docker container `eva-closure-fullschema-verify-20260906`.
- Database: `eva_operational_receipts_v2_20260912`; local role `supabase_admin`.
- Scope: only the receipt migration's two RPCs, private receipt relation, and two exact-identity indexes.
- No public port was mapped; no container configuration, database configuration, schema, data, or provider was changed.

The requested Supabase CLI `v2.111.0` Linux/arm64 assets were downloaded from the official release and verified against its official `checksums.txt`:

| Asset                                 | SHA-256 verified                                                   |
| ------------------------------------- | ------------------------------------------------------------------ |
| `supabase_2.111.0_linux_arm64.tar.gz` | `e84f7e247eefc5f38d78effa1ef2e8cd6d2a1af251121d99c1859b24953992c3` |
| `supabase_2.111.0_linux_arm64.apk`    | `b8d0a61914b4c8e719d3775f0d18fbfd5c63461d7ce5013102cf343a7db3c7b5` |

The target PostgreSQL image is Alpine/musl and deliberately has neither the glibc loader required by the tarball nor `libstdc++`/`libgcc` required by the APK binary. Rather than mutate that container, the verified glibc binary ran in the already-local `node:22-bookworm` image as an ephemeral, `--rm --read-only` container with all capabilities dropped, `no-new-privileges`, tmpfs-only runtime state, a read-only binary bind, and `--network container:eva-closure-fullschema-verify-20260906`. No port was published and the database URL named only `127.0.0.1` in that isolated network namespace.

The exact official command completed with `--type security --output-format json`. It returned four global `WARN` results, all `function_search_path_mutable`, for existing private functions outside this receipt scope: `eva_domain_required_capability`, `eva_json_hash`, `eva_workspace_domain`, and `eva_workspace_required_capability`. The result contained zero receipt-object findings: no result metadata or detail named `eva_whatsapp_receipt_record`, `eva_blast_receipts_read`, `eva_whatsapp_provider_receipts`, or either receipt index. Those four global baseline findings were not changed.

## Bounded receipt-object results

| Object                                               | Checked state                                                      | Result                                                                                |
| ---------------------------------------------------- | ------------------------------------------------------------------ | ------------------------------------------------------------------------------------- |
| `public.eva_whatsapp_receipt_record(uuid,text,text)` | `SECURITY DEFINER`, fixed `search_path=pg_catalog`, execute grants | `anon=false`, `authenticated=false`, `service_role=true`                              |
| `public.eva_blast_receipts_read(uuid,uuid[])`        | `SECURITY DEFINER`, fixed `search_path=pg_catalog`, execute grants | `anon=false`, `authenticated=true`, `service_role=false`                              |
| `private.eva_whatsapp_provider_receipts`             | RLS and DML grants                                                 | RLS enabled; `anon`, `authenticated`, and `service_role` have no direct DML privilege |
| `eva_blast_contact_provider_receipt_idx`             | exact `(sent_device_id, provider_message_id)` partial index        | present                                                                               |
| `eva_blast_attempt_provider_receipt_idx`             | exact `(device_id, provider_message_id)` partial index             | present                                                                               |

No new receipt-scope misconfiguration was reported by the official security-advisor run or observed by the bounded read-only catalog inspection. The four unrelated global warnings above remain separate, unmodified baseline findings.

## Follow-up gate

Before release certification, reconcile the four pre-existing private-function warnings through their own authority and rerun the advisor against the exact candidate SHA/database state. No automatic remediation is authorized by this report.
