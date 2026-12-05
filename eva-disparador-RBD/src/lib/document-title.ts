import { createIsomorphicFn } from "@tanstack/react-start";
import { getRequest } from "@tanstack/react-start/server";
import { isEvaPatientHost } from "./patient-host";

export const EVA_DOCUMENT_TITLE = "EVA | Ecossistema de Vendas Autônomas";
export const PATIENT_DOCUMENT_TITLE = "Portal do paciente | MobiMedical";

// The patient host must never flash the internal EVA brand before hydration, so the
// title comes from the request host on the server and from the location in the browser.
const currentHost = createIsomorphicFn()
  .server(() => getRequest().headers.get("host"))
  .client(() => window.location.host);

export function documentTitle(): string {
  try {
    return isEvaPatientHost(currentHost()) ? PATIENT_DOCUMENT_TITLE : EVA_DOCUMENT_TITLE;
  } catch {
    return EVA_DOCUMENT_TITLE;
  }
}
