import { useState, type FormEvent } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { usePatientAuth, type PatientSession } from "@/hooks/usePatientAuth";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { MOBIMEDICAL_PLAN_SUPPORT_URL } from "@/lib/mobimedical-contact";
import {
  formatPatientPhone,
  patientPhoneDigits,
  patientWhatsAppPhone,
} from "@/lib/patient-phone-format";
import { patientOtpRefusalMessage, patientOtpSentMessage } from "@/lib/patient-otp-timing";
import { PatientAuthLayout } from "@/components/patient/PatientAuthLayout";

const PHONE_ERRORS: Record<string, string> = {
  phone_invalid: "Informe um celular com DDD, por exemplo (41) 99999-9999.",
  phone_landline: "Esse número é de telefone fixo. Informe um celular com WhatsApp.",
  phone_in_use:
    "Esse número não pode ser usado nesta conta. Informe outro celular ou fale com a Eva pelo WhatsApp.",
  phone_rate_limited:
    "Já pedimos vários códigos agora. Aguarde um minuto e tente de novo: enviamos no máximo 3 códigos por hora.",
  patient_auth_unavailable:
    "O sistema está instável agora. Aguarde alguns minutos e tente de novo. Seus dados não foram perdidos.",
};
const phoneError = (failure: unknown) =>
  (failure instanceof Error && PHONE_ERRORS[failure.message]) ||
  "Não foi possível continuar. Entre de novo pelo código e tente outra vez.";

/**
 * Old account without phone that came in with the e-mail code: before
 * anything else it registers a WhatsApp number, confirmed by a code sent to
 * that number. Only then does the portal (and the PIN) open.
 */
export default function PatientPhoneEnrollment() {
  const auth = usePatientAuth();
  const [step, setStep] = useState<"phone" | "code">("phone");
  const [phone, setPhone] = useState(""),
    [code, setCode] = useState(""),
    [error, setError] = useState(""),
    [busy, setBusy] = useState(false),
    [sentAt, setSentAt] = useState<number | null>(null),
    [failures, setFailures] = useState(0);
  if (!auth) return null;
  const requestCode = async () => {
    const checked = patientWhatsAppPhone(phone);
    if (!checked.ok) {
      setError(PHONE_ERRORS[checked.reason === "landline" ? "phone_landline" : "phone_invalid"]);
      return;
    }
    if (sentAt !== null && Date.now() - sentAt < 60_000) {
      setError("Aguarde um minuto entre os pedidos de código.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      await patientAuthRequest("/phone/request", { phone: checked.international });
      setStep("code");
      setCode("");
      setSentAt(Date.now());
      setFailures(0);
    } catch (failure) {
      if (failure instanceof Error && failure.message === "authentication_required")
        await auth.refresh();
      setError(phoneError(failure));
    } finally {
      setBusy(false);
    }
  };
  const submit = async (event: FormEvent) => {
    event.preventDefault();
    if (step === "phone") return requestCode();
    if (!/^\d{6}$/.test(code)) {
      setError("Informe os 6 números do código.");
      return;
    }
    setBusy(true);
    setError("");
    try {
      const result = await patientAuthRequest<PatientSession>("/phone/verify", { code });
      setCode("");
      auth.accept(result);
      await auth.refresh();
    } catch (failure) {
      const refused = failure instanceof Error && failure.message === "authentication_required";
      if (refused) setFailures(failures + 1);
      setError(refused ? patientOtpRefusalMessage(sentAt, failures + 1) : phoneError(failure));
    } finally {
      setBusy(false);
    }
  };
  return (
    <PatientAuthLayout>
      <main className="patient-auth-main">
        <header>
          <p className="text-sm text-muted-foreground">MobiMedical · Portal do paciente</p>
          <h1 className="mt-2 text-2xl font-semibold">
            {step === "phone" ? "Cadastre seu celular" : "Confirme seu celular"}
          </h1>
        </header>
        <form noValidate className="space-y-4" onSubmit={(event) => void submit(event)}>
          {step === "phone" ? (
            <>
              <p>
                Você entrou com o código do e-mail. Para continuar, cadastre o seu celular com
                WhatsApp: os próximos códigos de acesso chegam por lá.
              </p>
              <label className="block">
                Celular com WhatsApp
                <Input
                  aria-label="Celular com WhatsApp"
                  autoComplete="tel-national"
                  inputMode="tel"
                  placeholder="(00) 00000-0000"
                  value={formatPatientPhone(phone)}
                  aria-invalid={error ? true : undefined}
                  aria-describedby={error ? "patient-phone-error" : undefined}
                  onChange={(event) => setPhone(patientPhoneDigits(event.target.value))}
                  required
                />
              </label>
            </>
          ) : (
            <>
              <p>
                Enviamos um código para o WhatsApp do número {formatPatientPhone(phone)}. O número
                só fica salvo na sua conta depois que você confirmar o código.
              </p>
              {sentAt !== null ? <p aria-live="polite">{patientOtpSentMessage(sentAt)}</p> : null}
              <label className="block">
                Código de 6 dígitos
                <Input
                  aria-label="Código de 6 dígitos"
                  autoComplete="one-time-code"
                  inputMode="numeric"
                  autoFocus
                  value={code}
                  aria-invalid={error ? true : undefined}
                  aria-describedby={error ? "patient-phone-error" : undefined}
                  onChange={(event) => setCode(event.target.value.replace(/\D/g, "").slice(0, 6))}
                  required
                />
              </label>
            </>
          )}
          {error ? (
            <p id="patient-phone-error" role="alert">
              {error}
            </p>
          ) : null}
          <Button type="submit" disabled={busy} className="w-full">
            {busy
              ? "Conferindo…"
              : step === "phone"
                ? "Receber código no WhatsApp"
                : "Confirmar celular"}
          </Button>
        </form>
        {step === "code" ? (
          <div className="grid gap-3">
            <Button
              type="button"
              variant="outline"
              className="h-auto min-h-11 w-full whitespace-normal"
              disabled={busy}
              onClick={() => void requestCode()}
            >
              Reenviar código
            </Button>
            <Button
              type="button"
              variant="link"
              className="min-h-11"
              disabled={busy}
              onClick={() => {
                setStep("phone");
                setError("");
              }}
            >
              Trocar o número
            </Button>
          </div>
        ) : null}
        <a
          className="block min-h-11 rounded-md border px-3 py-3 text-sm underline"
          href={MOBIMEDICAL_PLAN_SUPPORT_URL}
          target="_blank"
          rel="noreferrer"
        >
          Precisa de ajuda? Fale com a Eva pelo WhatsApp
        </a>
        <Button
          type="button"
          variant="link"
          className="w-full"
          disabled={busy}
          onClick={() => void auth.signOut().catch(() => undefined)}
        >
          Sair
        </Button>
      </main>
    </PatientAuthLayout>
  );
}
