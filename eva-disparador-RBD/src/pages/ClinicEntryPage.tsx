import { type FormEvent, useMemo, useState } from "react";
import { Link, useLocation } from "react-router-dom";
import { LoaderCircle, ShieldCheck } from "lucide-react";
import { BrandMark, GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { supabase } from "@/integrations/supabase/client";
import FirstAccessPage, { isSignedFirstAccessHandoff } from "@/pages/FirstAccessPage";

const CHALLENGE_RE = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{42,44}$/i;
const CPF_RE = /^\d{11}$/;

/**
 * The WhatsApp handoff is an opaque, short-lived capability. It is never a
 * patient identifier, password, or permanent browser session.
 */
export function getClinicHandoffChallenge(search: string): string | null {
  const value = new URLSearchParams(search).get("challenge")?.trim() ?? "";
  return CHALLENGE_RE.test(value) ? value : null;
}

export function normalizeClinicEntryCpf(value: string): string {
  return value.replace(/\D/g, "");
}

type EntryState = "identity" | "firstAccess" | "completed";

/**
 * Public handoff surface for a WhatsApp conversation. It intentionally does
 * not use Supabase Auth: the future Edge Function must verify the challenge
 * and CPF server-side before issuing any restricted clinical session.
 */
export default function ClinicEntryPage() {
  const location = useLocation();
  const challenge = useMemo(() => getClinicHandoffChallenge(location.search), [location.search]);
  const [cpf, setCpf] = useState("");
  const [entryState, setEntryState] = useState<EntryState>("identity");
  const [handoffToken, setHandoffToken] = useState<string | null>(null);
  const [submitting, setSubmitting] = useState(false);
  const [message, setMessage] = useState<string | null>(null);

  const unavailable = !challenge;

  const handleIdentitySubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    const normalizedCpf = normalizeClinicEntryCpf(cpf);
    if (!challenge || !CPF_RE.test(normalizedCpf)) {
      setMessage("Informe os 11 números do seu CPF para continuar.");
      return;
    }

    setSubmitting(true);
    setMessage(null);
    try {
      const { data, error } = await supabase.functions.invoke("eva-patient-clinic-handoff", {
        // This deliberately contains no e-mail, password, Auth user, lead or
        // browser-selected destination. The server owns identity and routing.
        body: { action: "confirm_identity", challenge, cpf: normalizedCpf },
      });
      if (error) throw error;
      const handoffToken =
        data &&
        typeof data === "object" &&
        "accepted" in data &&
        "handoffToken" in data &&
        data.accepted === true &&
        typeof data.handoffToken === "string"
          ? data.handoffToken
          : null;
      if (!handoffToken || !isSignedFirstAccessHandoff(handoffToken))
        throw new Error("clinic_handoff_not_accepted");
      setHandoffToken(handoffToken);
      setEntryState("firstAccess");
    } catch {
      // Do not disclose whether the challenge, CPF, or CRM record failed.
      setMessage("Não foi possível confirmar este acesso. Peça um novo link pelo WhatsApp.");
    } finally {
      setSubmitting(false);
    }
  };

  if (entryState === "firstAccess" && handoffToken) {
    return (
      <FirstAccessPage
        handoffChallenge={handoffToken}
        initialCpf={cpf}
        onCompleted={() => {
          setHandoffToken(null);
          setCpf("");
          setEntryState("completed");
        }}
      />
    );
  }

  return (
    <div className="flex min-h-svh items-center justify-center bg-background p-6">
      <GlassCard className="w-full max-w-md p-8">
        <div className="space-y-6">
          <div className="flex flex-col items-center gap-4 text-center">
            <BrandMark compact subtitle="Entrada da clínica" />
            <StatusBadge tone={unavailable ? "warning" : "info"}>
              <ShieldCheck className="size-3.5" />
              Atendimento iniciado pelo WhatsApp
            </StatusBadge>
            <div className="space-y-2">
              <h1 className="text-2xl font-semibold">
                {entryState === "completed" ? "Primeiro acesso concluído" : "Confirme seu CPF"}
              </h1>
              <p className="text-sm leading-6 text-muted-foreground">
                {entryState === "completed"
                  ? "Sua senha foi criada com segurança. Você já pode entrar no portal da clínica."
                  : "Você entrou pelo atendimento no WhatsApp. Seu CPF confirma o cadastro; ele não é senha."}
              </p>
            </div>
          </div>

          {unavailable ? (
            <p
              role="alert"
              className="rounded-md border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm"
            >
              Este link não é válido ou expirou. Solicite um novo link pelo WhatsApp.
            </p>
          ) : entryState === "identity" ? (
            <form className="space-y-4" onSubmit={handleIdentitySubmit}>
              <div className="space-y-2">
                <Label htmlFor="eva-clinic-entry-cpf">CPF</Label>
                <Input
                  id="eva-clinic-entry-cpf"
                  value={cpf}
                  onChange={(event) => setCpf(normalizeClinicEntryCpf(event.target.value))}
                  autoComplete="off"
                  inputMode="numeric"
                  maxLength={11}
                  placeholder="Somente números"
                  disabled={submitting}
                  required
                />
              </div>
              {message ? (
                <p
                  role="status"
                  className="rounded-md border border-border bg-muted/30 px-3 py-2 text-sm"
                >
                  {message}
                </p>
              ) : null}
              <Button type="submit" className="w-full" disabled={submitting}>
                {submitting ? (
                  <LoaderCircle className="size-4 animate-spin" />
                ) : (
                  <ShieldCheck className="size-4" />
                )}
                {submitting ? "Confirmando..." : "Entrar na clínica"}
              </Button>
            </form>
          ) : (
            <div className="space-y-4">
              <p
                role="status"
                className="rounded-md border border-border bg-muted/30 px-3 py-2 text-sm"
              >
                Primeiro acesso concluído. Acesse o portal para continuar.
              </p>
              <Button asChild className="w-full">
                <Link to="/login">Ir para o login</Link>
              </Button>
            </div>
          )}

          <p className="text-center text-xs leading-5 text-muted-foreground">
            O acesso é temporário até a validação do código recebido no WhatsApp. Nunca informe seu
            CPF como senha.
          </p>
        </div>
      </GlassCard>
    </div>
  );
}
