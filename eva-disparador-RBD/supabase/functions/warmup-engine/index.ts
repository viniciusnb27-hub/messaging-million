// Retired: the internal Yatta Aquecimento engine (Eva chips talking to each
// other, PR #532) is switched off for good. The owner decided that warm-up is
// done by Automind (automind-warmup). This function sends nothing, reads no
// credential and answers 410 to every action, including the scheduler tick.
// Its database RPCs (plan, script, claim, record) lost EXECUTE in
// 20261020220000_eva_automind_warmup.sql; no table or row was dropped.
//
// Kept deployed (not deleted) so an old client or scheduler gets a clear
// answer instead of a 404.
import {
  errorResponse,
  handlePreflight,
  HttpError,
  requirePost,
  requireUser,
} from "../_shared/request-security.ts";

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;
  try {
    requirePost(request);
    await requireUser(request);
    throw new HttpError(
      410,
      "warmup_engine_retired",
      "O motor interno de aquecimento foi desligado. O aquecimento agora é pelo Automind (painel /warmup).",
    );
  } catch (error) {
    return errorResponse(request, error);
  }
});
