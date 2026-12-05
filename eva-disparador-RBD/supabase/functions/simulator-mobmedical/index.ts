import { createDryRunPatientSession } from "../_shared/clinic-runtime-boundaries.ts";
import { normalizeSpecialties } from "../_shared/clinic-catalog.ts";
import {
  createServiceClient,
  errorResponse,
  handlePreflight,
  HttpError,
  jsonResponse,
  logEvent,
  readValidatedJson,
  requireOwnedRecord,
  requirePost,
  requireUser,
  z,
} from "../_shared/request-security.ts";

const actionSchema = z.enum([
  "list_specialties",
  "list_days",
  "list_times",
  "list_doctors",
  "create_consultation",
  "magic_link",
  "create_test_account",
]);

const baseRequestSchema = z.object({
  agent_id: z.string().uuid(),
  action: actionSchema,
  params: z.record(z.string(), z.unknown()).default({}),
  mode: z.enum(["dryrun", "prod"]).default("dryrun"),
});

const EXTERNAL_EFFECTS_OFF = new HttpError(
  403,
  "external_effects_off",
  "O simulador clínico permanece somente em dry-run.",
);

const specialtySchema = z.union([z.string().trim().min(1).max(64), z.number()]);
const dateSchema = z.string().regex(/^\d{4}-\d{2}-\d{2}$/);
const timeSchema = z.string().regex(/^\d{2}:\d{2}$/);
const cpfSchema = z.string().trim().min(11).max(32);
const optionalNameSchema = z.string().trim().min(1).max(200).optional();
const optionalPhoneSchema = z.string().trim().min(8).max(32).optional();

const listDaysSchema = z.object({
  specialty: specialtySchema,
  patient_cpf: cpfSchema.optional(),
});

const listTimesSchema = z.object({
  specialty: specialtySchema,
  date: dateSchema,
  patient_cpf: cpfSchema.optional(),
});

const listDoctorsSchema = z.object({
  specialty: specialtySchema,
  date: dateSchema,
  time: timeSchema,
});

const createConsultationSchema = z.object({
  patient_cpf: cpfSchema,
  specialty_id: specialtySchema,
  date: dateSchema,
  time: timeSchema,
  doctor_id: z.union([z.string().trim().min(1).max(64), z.number()]).optional(),
  is_real_doctor: z.boolean().optional(),
  name: optionalNameSchema,
  phone: optionalPhoneSchema,
});

const magicLinkSchema = z.object({
  cpf: cpfSchema,
  name: optionalNameSchema,
  phone: optionalPhoneSchema,
});

const createTestAccountSchema = z.object({
  cpf: cpfSchema,
  name: optionalNameSchema,
  phone: optionalPhoneSchema,
});

function parseParams<T>(schema: z.ZodType<T>, params: Record<string, unknown>): T {
  const parsed = schema.safeParse(params);
  if (!parsed.success) {
    throw new HttpError(400, "invalid_payload", "Payload inválido.");
  }
  return parsed.data;
}

function saoPauloDatePlusDays(days: number): string {
  const now = new Date();
  const spNow = new Date(now.toLocaleString("en-US", { timeZone: "America/Sao_Paulo" }));
  spNow.setDate(spNow.getDate() + (Number.isFinite(days) ? days : 0));
  const year = spNow.getFullYear();
  const month = String(spNow.getMonth() + 1).padStart(2, "0");
  const day = String(spNow.getDate()).padStart(2, "0");
  return `${year}-${month}-${day}`;
}

async function loadClinicContext(service: ReturnType<typeof createServiceClient>, agentId: string) {
  const { data: clinicConfig, error } = await service
    .from("agent_clinic_config")
    .select("enabled, free_trial_tag_name, free_trial_days, free_trial_set_expiry")
    .eq("agent_id", agentId)
    .maybeSingle();

  if (error) {
    throw new HttpError(
      500,
      "clinic_config_lookup_failed",
      "Falha ao carregar a configuração da clínica.",
    );
  }
  if (!clinicConfig?.enabled) {
    throw new HttpError(400, "clinic_disabled", "Integração da clínica desativada neste agente.");
  }

  return clinicConfig;
}

// Simulação sem LSX: nomes sintéticos de propósito. A lista real de
// especialidades só existe na LSX (fonte única: _shared/clinic-catalog.ts).
function dryRunSpecialties() {
  return normalizeSpecialties([
    { id: "SIM-1", name: "Especialidade simulada A" },
    { id: "SIM-2", name: "Especialidade simulada B" },
    { id: "SIM-3", name: "Simulação com preço de psicólogo" },
  ]);
}

function dryRunDays() {
  return [saoPauloDatePlusDays(0), saoPauloDatePlusDays(1), saoPauloDatePlusDays(2)];
}

function dryRunTimes() {
  return ["09:00", "10:30", "14:00", "16:30"];
}

function dryRunDoctors() {
  return [
    { id: "DRYRUN_DOC_1", name: "Profissional de Plantão", is_real: true },
    { id: "DRYRUN_DOC_2", name: "Equipe Clínica", is_real: false },
  ];
}

Deno.serve(async (request) => {
  const preflight = handlePreflight(request);
  if (preflight) return preflight;

  try {
    requirePost(request);
    const user = await requireUser(request);
    const input = await readValidatedJson(request, baseRequestSchema);
    const service = createServiceClient();

    await requireOwnedRecord(service, "agents", input.agent_id, user.id);
    if (input.mode === "prod") throw EXTERNAL_EFFECTS_OFF;
    const clinicConfig = await loadClinicContext(service, input.agent_id);

    switch (input.action) {
      case "list_specialties": {
        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: dryRunSpecialties(),
        });
      }

      case "list_days": {
        const params = parseParams(listDaysSchema, input.params);
        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: dryRunDays(),
        });
      }

      case "list_times": {
        const params = parseParams(listTimesSchema, input.params);
        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: dryRunTimes(),
        });
      }

      case "list_doctors": {
        const params = parseParams(listDoctorsSchema, input.params);
        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: dryRunDoctors(),
        });
      }

      case "create_consultation": {
        const params = parseParams(createConsultationSchema, input.params);
        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: {
            success: true,
            consultation_code: `DRYRUN-${Date.now()}`,
            consultation_id: "DRYRUN",
            scheduled_for: `${params.date}T${params.time}:00-03:00`,
            patient_link: "https://exemplo.dryrun/consulta/DRYRUN",
            is_paid: false,
            price: 0,
          },
        });
      }

      case "magic_link": {
        parseParams(magicLinkSchema, input.params);
        if (input.mode === "dryrun") {
          return jsonResponse(request, 200, {
            ok: true,
            action: input.action,
            mode: "dryrun",
            result: createDryRunPatientSession(),
          });
        }

        throw new HttpError(
          403,
          "verification_required",
          "A identidade do paciente precisa ser verificada antes de liberar o acesso.",
        );
      }

      case "create_test_account": {
        const params = parseParams(createTestAccountSchema, input.params);
        const cpf = params.cpf.replace(/\D/g, "");
        if (cpf.length !== 11) {
          return jsonResponse(request, 200, {
            ok: false,
            action: input.action,
            error: "CPF inválido para criar conta de teste.",
          });
        }

        const tagName = clinicConfig.free_trial_tag_name || "Usuário teste 7 dias";
        const days = Number(clinicConfig.free_trial_days ?? 7);
        const setExpiry = clinicConfig.free_trial_set_expiry !== false;
        const expiry = setExpiry ? saoPauloDatePlusDays(days) : undefined;

        return jsonResponse(request, 200, {
          ok: true,
          action: input.action,
          mode: "dryrun",
          result: {
            tag: { id: "DRYRUN_TAG", name: tagName },
            patient: {
              accepted: true,
              patient_id: "DRYRUN_PATIENT",
              plan_expiry_date: expiry ?? null,
            },
            plan_expiry_date: expiry ?? null,
            note: "dry-run: nenhuma chamada real",
          },
        });
      }
    }
  } catch (error) {
    logEvent("simulator_mobmedical_failed", {
      error_type: error instanceof Error ? error.name : typeof error,
    });
    return errorResponse(request, error);
  }
});
