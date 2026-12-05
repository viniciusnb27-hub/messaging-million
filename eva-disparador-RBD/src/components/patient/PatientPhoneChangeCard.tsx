import { useEffect, useState } from "react";
import { Input } from "@/components/ui/input";
import { isPatientBffEnabled, patientAuthRequest } from "@/lib/patient-auth-client";

/**
 * "Trocar número" no perfil do paciente (flag eva.troca_numero_otp_duplo, 20261031232930).
 * Só aparece quando o servidor diz que a troca está ligada para esta conta. Um código vai ao
 * número atual (o seguro) e outro ao novo; os dois são digitados aqui. Nenhum número completo
 * volta do servidor: só os 4 últimos dígitos.
 */
type Step = "idle" | "phone" | "codes" | "done";

const ERRORS: Record<string, string> = {
  phone_invalid: "Esse número não parece um celular. Confira o DDD e os 9 dígitos.",
  phone_landline: "Use um número de celular com WhatsApp, não um telefone fixo.",
  phone_unavailable: "Não foi possível usar este número. Confira o número ou fale com a gente.",
  phone_change_pin_recent:
    "Por segurança, o número só pode ser trocado 24 horas depois de criar ou trocar o PIN.",
  phone_same: "Esse já é o número da sua conta.",
  phone_rate_limited: "Você já pediu vários códigos. Tente de novo daqui a uma hora.",
  phone_change_unavailable: "A troca de número não está disponível para a sua conta agora.",
  phone_change_code_invalid: "Um dos códigos está incorreto. Confira os dois e tente de novo.",
  phone_change_expired: "Os códigos expiraram. Peça a troca de novo.",
  authentication_required:
    "Por segurança, entre de novo com o seu PIN neste aparelho e peça a troca outra vez.",
};

function errorText(error: unknown) {
  const code = error instanceof Error ? error.message : "";
  return ERRORS[code] ?? "Não foi possível concluir agora. Tente de novo em alguns minutos.";
}

const digits = (value: string) => value.replace(/\D/g, "");

export function PatientPhoneChangeCard() {
  const [enabled, setEnabled] = useState(false);
  const [step, setStep] = useState<Step>("idle");
  const [phone, setPhone] = useState("");
  const [codeOld, setCodeOld] = useState("");
  const [codeNew, setCodeNew] = useState("");
  const [hints, setHints] = useState({ old: "", new: "" });
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState<string | null>(null);

  useEffect(() => {
    if (!isPatientBffEnabled()) return;
    let active = true;
    patientAuthRequest<{ enabled?: boolean }>("/phone-change/status", {})
      .then((status) => {
        if (active) setEnabled(status.enabled === true);
      })
      .catch(() => undefined);
    return () => {
      active = false;
    };
  }, []);

  if (!enabled) return null;

  const request = async () => {
    setBusy(true);
    setError(null);
    try {
      const sent = await patientAuthRequest<{ oldHint?: string; newHint?: string }>(
        "/phone-change/request",
        { phone: digits(phone) },
      );
      setHints({ old: sent.oldHint ?? "", new: sent.newHint ?? "" });
      setCodeOld("");
      setCodeNew("");
      setStep("codes");
    } catch (failure) {
      setError(errorText(failure));
    } finally {
      setBusy(false);
    }
  };

  const verify = async () => {
    setBusy(true);
    setError(null);
    try {
      const done = await patientAuthRequest<{ phoneHint?: string }>("/phone-change/verify", {
        codeOld,
        codeNew,
      });
      setHints((current) => ({ ...current, new: done.phoneHint ?? current.new }));
      setStep("done");
    } catch (failure) {
      const message = failure instanceof Error ? failure.message : "";
      if (message === "phone_change_expired") setStep("phone");
      setError(errorText(failure));
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="patient-field grid gap-3" aria-live="polite">
      {step === "idle" ? (
        <button type="button" className="patient-button-secondary" onClick={() => setStep("phone")}>
          Trocar número de WhatsApp
        </button>
      ) : null}
      {step === "phone" ? (
        <form
          className="grid gap-2"
          onSubmit={(event) => {
            event.preventDefault();
            void request();
          }}
        >
          <label className="grid gap-1 text-sm">
            Número novo de WhatsApp, com DDD
            <Input
              aria-label="Número novo de WhatsApp"
              inputMode="tel"
              autoComplete="tel-national"
              placeholder="(11) 91234-5678"
              value={phone}
              onChange={(event) => setPhone(event.target.value.slice(0, 20))}
              required
            />
          </label>
          <p className="patient-muted text-sm">
            Vamos enviar um código para o número atual e outro para o número novo.
          </p>
          <div className="flex gap-2">
            <button
              type="submit"
              className="patient-button"
              disabled={busy || digits(phone).length < 10}
            >
              {busy ? "Enviando…" : "Enviar códigos"}
            </button>
            <button
              type="button"
              className="patient-button-secondary"
              onClick={() => setStep("idle")}
            >
              Cancelar
            </button>
          </div>
        </form>
      ) : null}
      {step === "codes" ? (
        <form
          className="grid gap-2"
          onSubmit={(event) => {
            event.preventDefault();
            void verify();
          }}
        >
          <label className="grid gap-1 text-sm">
            Código recebido no número atual{hints.old ? ` (final ${hints.old})` : ""}
            <Input
              aria-label="Código do número atual"
              inputMode="numeric"
              autoComplete="one-time-code"
              value={codeOld}
              onChange={(event) => setCodeOld(digits(event.target.value).slice(0, 6))}
              required
            />
          </label>
          <label className="grid gap-1 text-sm">
            Código recebido no número novo{hints.new ? ` (final ${hints.new})` : ""}
            <Input
              aria-label="Código do número novo"
              inputMode="numeric"
              value={codeNew}
              onChange={(event) => setCodeNew(digits(event.target.value).slice(0, 6))}
              required
            />
          </label>
          <button
            type="submit"
            className="patient-button"
            disabled={busy || codeOld.length !== 6 || codeNew.length !== 6}
          >
            {busy ? "Conferindo…" : "Confirmar troca"}
          </button>
        </form>
      ) : null}
      {step === "done" ? (
        <p role="status" className="text-sm">
          Pronto! O WhatsApp da sua conta agora é o número final {hints.new}. Avisamos os dois
          números, e os outros aparelhos conectados foram desconectados.
        </p>
      ) : null}
      {error ? (
        <p role="alert" className="text-sm">
          {error}
        </p>
      ) : null}
    </div>
  );
}
