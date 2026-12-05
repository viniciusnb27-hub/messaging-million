import {
  errorResponse,
  handlePreflight,
  HttpError,
  readValidatedJson,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const createPatientPayloadSchema = z
  .object({
    name: z.string().trim().min(1).max(200),
    cpf: z.string().trim().min(11).max(32),
    phone: z.string().trim().min(8).max(32).optional(),
    email: z.string().trim().email().max(320).optional(),
  })
  .passthrough();

const requestSchema = z.object({
  agent_id: z.string().uuid(),
  payload: createPatientPayloadSchema,
});

const EXTERNAL_EFFECTS_OFF = new HttpError(
  403,
  "external_effects_off",
  "O simulador clínico permanece somente em dry-run.",
);

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    await requireUser(request);
    await readValidatedJson(request, requestSchema);
    throw EXTERNAL_EFFECTS_OFF;
  } catch (error) {
    return errorResponse(request, error);
  }
});
