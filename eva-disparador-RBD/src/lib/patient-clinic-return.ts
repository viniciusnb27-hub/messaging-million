import { configuredPatientHost } from "./patient-host";

const CRM_HOST = "crm.yattatecnologia.com";
const PATIENT_PORTAL_PATH = "/cliente/saude";
const CALLBACK_CODE_PATTERN = /^[A-Za-z0-9]{1,64}$/;
const CALLBACK_STATUS_PATTERN = /^[A-Za-z0-9_-]{1,32}$/;

type ClinicCallback = { code: string; status: string };

export type ClinicReturnNotice = {
  kind: "canceled" | "completed" | "pending";
  title: string;
  message: string;
};

function callbackValues(search: string): ClinicCallback | null {
  const params = new URLSearchParams(search.startsWith("?") ? search.slice(1) : search);
  const codes = params.getAll("consultation_code");
  const statuses = params.getAll("status");
  if (codes.length !== 1 || statuses.length !== 1) return null;

  const code = codes[0].trim();
  const status = statuses[0].trim();
  if (!CALLBACK_CODE_PATTERN.test(code) || !CALLBACK_STATUS_PATTERN.test(status)) return null;
  return { code, status: status.toUpperCase() };
}

/**
 * Converts provider callback metadata into display-only guidance. A callback
 * query never proves that a clinician completed the consultation.
 */
export function parseClinicReturn(search: string): ClinicReturnNotice | null {
  const callback = callbackValues(search);
  if (!callback) return null;

  if (callback.status === "CANCELED" || callback.status === "CANCELLED") {
    return {
      kind: "canceled",
      title: "Retorno do atendimento",
      message:
        "O serviço de atendimento informou que esta consulta foi cancelada. Se ainda precisa falar com um médico, solicite um novo atendimento.",
    };
  }

  // LSX sends ABANDONED when the patient left the queue before a doctor joined:
  // the visit is over (EVA closes it on the next start), so offer a new one.
  if (callback.status === "ABANDONED") {
    return {
      kind: "canceled",
      title: "Retorno do atendimento",
      message:
        "Você saiu da fila antes de ser atendido. Se ainda precisa falar com um médico, solicite um novo atendimento.",
    };
  }

  if (callback.status === "COMPLETED") {
    return {
      kind: "completed",
      title: "Retorno do atendimento",
      message:
        "Recebemos o retorno do serviço. A equipe ainda precisa confirmar a conclusão do atendimento.",
    };
  }

  return {
    kind: "pending",
    title: "Retorno do atendimento",
    message:
      "O estado do atendimento ainda não foi confirmado. Aguarde a conferência da equipe antes de tentar novamente.",
  };
}

/** Compatibility API used by the patient portal to recover legacy returns. */
export function patientPortalRecoveryUrl(hostname: string, search: string): string | null {
  return patientPortalClinicReturnUrl(hostname, "/cliente/saude", search);
}

function clinicCallbackSearch(pathname: string, search: string): string | null {
  if (pathname === "/cliente/saude") return search;
  if (pathname !== "/login") return null;

  const params = new URLSearchParams(search.startsWith("?") ? search.slice(1) : search);
  const nextValues = params.getAll("next");
  if (nextValues.length !== 1) return null;

  const next = nextValues[0];
  if (!next.startsWith("/") || next.startsWith("//") || next.includes("\\")) return null;
  try {
    const target = new URL(next, `https://${CRM_HOST}`);
    if (target.origin !== `https://${CRM_HOST}` || target.pathname !== "/cliente/saude")
      return null;
    return target.search;
  } catch {
    return null;
  }
}

/**
 * Resolves LSX's legacy CRM return to the one patient portal URL. It accepts
 * only the direct callback route or the same route nested in the CRM login's
 * `next` parameter, and forwards bounded display metadata only.
 */
export function patientPortalClinicReturnUrl(
  host: string | null | undefined,
  pathname: string,
  search: string,
): string | null {
  const normalizedHost = host?.trim().toLowerCase().replace(/\.$/, "") ?? "";
  if (normalizedHost !== CRM_HOST) return null;

  const callbackSearch = clinicCallbackSearch(pathname, search);
  if (!callbackSearch) return null;
  const callback = callbackValues(callbackSearch);
  if (!callback) return null;

  const target = new URL(`https://${configuredPatientHost()}${PATIENT_PORTAL_PATH}`);
  target.searchParams.set("consultation_code", callback.code);
  target.searchParams.set("status", callback.status);
  return target.toString();
}
