// Explicitly read-only visual fixture. Never import the real Auth helper here.
export class PatientAccountSettingsError extends Error {
  constructor() {
    super("Esta é uma prévia visual. Senhas e e-mails não são alterados aqui.");
    this.name = "PatientAccountSettingsError";
  }
}

export async function updatePatientPassword(): Promise<never> {
  throw new PatientAccountSettingsError();
}

export async function updatePatientContactEmail(): Promise<never> {
  throw new PatientAccountSettingsError();
}

export async function readPatientContactEmail(): Promise<null> {
  return null;
}
