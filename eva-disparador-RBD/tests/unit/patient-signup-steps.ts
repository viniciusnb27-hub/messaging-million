// Drives the sign-up wizard (PatientSignupWizard) the way a patient does: one
// question per step. Shared by the sign-up tests; not a test file itself.
import { fireEvent, screen } from "@testing-library/react";

export type SignupAnswers = {
  name?: string;
  cpf?: string;
  phone: string;
  company?: boolean;
  /** Leave the consent box as it is (to test the refusal). */
  skipConsent?: boolean;
};

export function continueStep() {
  fireEvent.click(screen.getByRole("button", { name: "Continuar" }));
}

/** "Para quem é o cadastro?": Pessoa física (default) or Pessoa jurídica. */
export function chooseKind(company = false) {
  fireEvent.click(screen.getByLabelText(company ? /Pessoa jurídica/ : /Pessoa física/));
  continueStep();
}

export async function answerName(name: string) {
  fireEvent.change(await screen.findByLabelText("Nome completo"), { target: { value: name } });
  continueStep();
}

export async function answerCpf(cpf: string, label: string | RegExp = "CPF") {
  fireEvent.change(await screen.findByLabelText(label), { target: { value: cpf } });
  continueStep();
}

export async function answerPhone(phone: string) {
  fireEvent.change(await screen.findByLabelText("Celular com DDD"), { target: { value: phone } });
  continueStep();
}

/** On the review: tick the consent and ask for the WhatsApp code. */
export async function sendFromReview(skipConsent = false) {
  await screen.findByRole("heading", { name: "Confira seus dados" });
  const consent = screen.getByRole("checkbox");
  if (!skipConsent && !(consent as HTMLInputElement).checked) fireEvent.click(consent);
  fireEvent.click(screen.getByRole("button", { name: "Receber código no WhatsApp" }));
}

/** From the first step to "Receber código no WhatsApp". */
export async function fillSignupWizard(answers: SignupAnswers) {
  chooseKind(answers.company);
  await answerName(answers.name ?? "Maria da Silva");
  await answerCpf(
    answers.cpf ?? "52998224725",
    answers.company ? "CPF do responsável pelo cadastro" : "CPF",
  );
  await answerPhone(answers.phone);
  await sendFromReview(answers.skipConsent);
}

/** On the review: "Alterar" one answer and come back to the review. */
export async function changeOnReview(field: "nome" | "cpf" | "celular", value: string) {
  fireEvent.click(screen.getByRole("button", { name: `Alterar ${field}` }));
  const label = field === "nome" ? "Nome completo" : field === "cpf" ? "CPF" : "Celular com DDD";
  fireEvent.change(await screen.findByLabelText(label), { target: { value } });
  continueStep();
  await screen.findByRole("heading", { name: "Confira seus dados" });
}

export function typeSignupCode(code: string) {
  fireEvent.change(screen.getByLabelText("Código de 6 dígitos"), { target: { value: code } });
  fireEvent.click(screen.getByRole("button", { name: "Criar meu acesso" }));
}

export async function createSignupPin(pin: string) {
  fireEvent.change(await screen.findByLabelText("PIN de 4 números"), { target: { value: pin } });
  fireEvent.change(screen.getByLabelText("Repita o PIN"), { target: { value: pin } });
  fireEvent.click(screen.getByRole("button", { name: "Salvar PIN" }));
}

/** The two legal steps of the wizard (Política de Privacidade, Termos de Uso). */
export async function acceptLegalSteps() {
  await screen.findByRole("heading", { name: "Política de Privacidade" });
  fireEvent.click(await screen.findByLabelText("Li e aceito a Política de Privacidade"));
  fireEvent.click(screen.getByRole("button", { name: "Aceitar e continuar" }));
  await screen.findByRole("heading", { name: "Termos de Uso" });
  fireEvent.click(
    await screen.findByLabelText("Li e aceito os Termos de Uso e as condições de contratação"),
  );
  fireEvent.click(screen.getByRole("button", { name: "Aceitar e continuar" }));
}
