# Direct certification — bounded forward fix

This record supersedes the assumption that `ee0daa961415c141b8fcc2ee54034c329c2cf425` could be published unchanged. Its direct certification discovered one HIGH dependency advisory and two stale SQL fixtures. No production publication or provider effect occurred.

## Scope and evidence

- `js-yaml` changes only from 4.3.1 to 4.3.2 in the existing package/workspace overrides and both lockfiles. The upstream [GHSA-2883-xcg3-v3hh](https://github.com/nodeca/js-yaml/security/advisories/GHSA-2883-xcg3-v3hh) identifies 4.3.2 as the patched version. No unrelated dependency version was changed.
- The dual-agent SQL fixture now supplies the product/pipeline relationship required by the already-deployed product-routing guard. Both successful and draining route reasons follow the current resolver contract. A new wrong-product negative assertion preserves the fail-closed behavior; runtime SQL is unchanged.
- The billing SQL fixture resolves the unique active `MOBIMEDICAL` product instead of referring to an unseeded UUID. Financial authorization, idempotency, payment and entitlement assertions remain in place.
- Dependencies for this attempt are installed in an exclusive local directory. The old shared `node_modules` target is preserved; only this worktree's symlink changes.

The prior candidate passed 1,735 unit tests, 96 Deno entry points, application/worker types, formatter, lint (zero errors, 341 baseline warnings), static and financial contracts, and 38 desktop/mobile browser tests. Its original Dockerfile produced Linux/amd64 image config `sha256:b8e37def97d3220417668d52ba1d83ed7f861f1b5de8f6ae231e065019747478` with exact-SHA labels. Those receipts are historical/source provenance, not a complete certificate for the new dependency state. The forward-fix SHA requires renewed dependency-sensitive certification.

## Isolated database equivalence

The database contains no production export or credential. A dedicated network-none container uses Supabase PostgreSQL 17.6 image `17.6.1.165`, digest `28f0e16a019e648089fc1a6d333549a55548f6019c15ae4bd7cd58b989027518`. This matches the previously validated local PostgreSQL package; CLI 2.111.0 advertises package `17.6.1.156`, so packaging is not claimed identical. PostgreSQL major and engine patch remain 17.6.

Official Auth 2.194.0 and Storage 1.67.20 migration-only commands supplied the standard Supabase schemas without starting public services. CLI 2.111.0 applied all 303 application migrations, ending at `20260912164008`.

The data-specific historical pipeline-consolidation migration requires two named pipelines and a company. A reviewed synthetic fixture supplies only these prerequisites, using the migration's hard-coded identifiers but fictitious ownership/company data. It does not skip or edit any historical migration and is forbidden in production. Fixture SHA-256: `71662cac1aa8314281df33ee593713e8c358df77c63e03b81466b904375479a2`.

The CLI test wrapper requires Docker access. Instead of exposing the host Docker socket inside the runner, the same official `pg_prove:3.36` image (digest `eda7c5e68719e9c8287e78c017118407b48df904a51c935f5ab6098b8c0bc6bc`) runs directly in the database container's network namespace. pgTAP is installed in `extensions` before running all 91 `.sql` files. The 92nd directory entry is documentation, not a skipped test. There are no published ports, real providers or production writes.

## Security classification

The HIGH advisory is repaired; the post-fix production audit has zero HIGH/CRITICAL, 14 moderate and one low package advisories. The unchanged baseline advisories were reviewed by execution condition rather than suppressed:

- React Router is used in declarative SPA mode, not Data Router/SSR error hydration; external `next` navigation passes the fixed-origin `safeNextPath` check.
- The application uses text/vector jsPDF rendering, not `IN_PLACE` sanitizer hooks or HTML rendering.
- PostCSS processes reviewed build sources, not user-supplied CSS/maps, and is absent from the runtime output.
- MCP routes are compiled and authenticated; this is not a claim that MCP is disabled. The affected Hono middleware/SSG/parser, Express and `qs` paths are absent from the bundled runtime. The final image copies `.output`, not the dependency tree, and runs Linux rather than the Windows condition of the static-server advisory.

These are conditional LOW exposure assessments for the current code/artefact, not universal claims that the packages are invulnerable. Changes introducing those paths require renewed assessment. Existing policy's HIGH audit threshold is unchanged.

The four remote `function_search_path_mutable` warnings concern SQL `IMMUTABLE`, `SECURITY INVOKER` helpers containing only catalog built-ins, with no table or dynamic SQL access. Current exposure was classified LOW; no function grants or historical migration were modified. A separately scoped explicit search-path hardening remains advisory hygiene, not a hidden exception.

## Operational boundary

Read-only inspection found the three pending message jobs bound to a disconnected device and no current reply scope with capacity. Two other device/product bindings were connected; no reassignment, queue replay or scope creation was performed. The scheduler retains `AGENT_REPLIES_ENABLED=true`, `EVA_AGENT_REPLIES_ENABLED=true`, `OUTBOUND_MESSAGES_ENABLED=false` and `WHATSAPP_CAMPAIGNS_ENABLED=false`.

The publication scope remains exactly one receipt migration, one webhook function and the immutable web/scheduler image. Real inbound response, campaign start, sale, payment and clinical access need their own consented receipts. The requested direct path replaces GitHub Actions execution, never quality or external-effect controls. Remote repository settings currently show no classic branch protection or ruleset; none was changed or bypassed.

State: `FORWARD_FIX_RECERTIFICATION_REQUIRED`. Record the final SHA and gate results in a separate release decision after the checks actually complete.
