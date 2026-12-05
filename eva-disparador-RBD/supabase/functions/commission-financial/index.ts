/**
 * Legacy finance bridge tombstone.
 *
 * EVA V11 owns financial reads and internal commands through Supabase RPCs.
 * Keep this deployed endpoint fail-closed so stale clients cannot make any
 * third-party financial request while the legacy integration is retired.
 */
Deno.serve(() =>
  Response.json(
    {
      error: {
        code: "legacy_finance_bridge_retired",
        message: "Use o Financeiro EVA para consultar e operar dados financeiros.",
      },
    },
    { status: 410 },
  ),
);
