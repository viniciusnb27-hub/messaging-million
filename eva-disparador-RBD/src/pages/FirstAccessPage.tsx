import { type FormEvent, useState } from "react";
import { Link } from "react-router-dom";
import { LoaderCircle, MessageCircle, ShieldCheck } from "lucide-react";
import { BrandMark, GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useAuth } from "@/hooks/useAuth";

const SIGNED_HANDOFF_RE = /^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\.[A-Za-z0-9_-]{42,44}$/i;

export function isSignedFirstAccessHandoff(value: string): boolean {
  return SIGNED_HANDOFF_RE.test(value.trim());
}

type FirstAccessPageProps = {
  handoffChallenge: string;
  initialCpf?: string;
  onCompleted?: () => void;
};

export default function FirstAccessPage({
  handoffChallenge,
  initialCpf = "",
  onCompleted,
}: FirstAccessPageProps) {
  const { requestFirstAccess } = useAuth();
  const [otp, setOtp] = useState("");
  const [cpf, setCpf] = useState(initialCpf);
  const [password, setPassword] = useState("");
  const [submitting, setSubmitting] = useState(false);
  const [message, setMessage] = useState<string | null>(null);
  const [completed, setCompleted] = useState(false);

  const handleSubmit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (!isSignedFirstAccessHandoff(handoffChallenge)) {
      setMessage("Este link de primeiro acesso não é válido ou expirou.");
      return;
    }
    setMessage(null);
    setSubmitting(true);
    try {
      const result = await requestFirstAccess(handoffChallenge, otp, cpf, password);
      if (result.error) {
        setMessage(result.error.message);
      } else if (result.completed === true) {
        setOtp("");
        setCpf("");
        setPassword("");
        setCompleted(true);
        onCompleted?.();
      } else {
        setMessage("Não foi possível concluir o primeiro acesso.");
      }
    } catch {
      setMessage("Não foi possível concluir o primeiro acesso.");
    } finally {
      setSubmitting(false);
    }
  };

  const unavailable = !isSignedFirstAccessHandoff(handoffChallenge);

  return (
    <div className="flex min-h-svh items-center justify-center bg-background p-6">
      <GlassCard className="w-full max-w-md p-8">
        <div className="space-y-6">
          <div className="flex flex-col items-center gap-4 text-center">
            <BrandMark compact subtitle="Primeiro acesso EVA" />
            <StatusBadge tone={unavailable ? "warning" : "info"}>
              <ShieldCheck className="size-3.5" />
              Link temporário protegido
            </StatusBadge>
            <div className="space-y-2">
              <h1 className="text-2xl font-semibold">Concluir primeiro acesso</h1>
              <p className="text-sm leading-6 text-muted-foreground">
                Este link veio da conversa verificada no WhatsApp e só pode ser usado uma vez.
                Informe o código recebido no WhatsApp, seu CPF e crie uma senha.
              </p>
            </div>
          </div>

          {unavailable ? (
            <p
              role="alert"
              className="rounded-md border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm"
            >
              Este link de primeiro acesso não é válido ou expirou. Solicite um novo link pelo
              WhatsApp.
            </p>
          ) : completed ? (
            <div className="space-y-4">
              <p
                role="status"
                className="rounded-md border border-border bg-muted/30 px-3 py-2 text-sm"
              >
                Primeiro acesso concluído. Você já pode entrar com seu CPF ou celular e a nova
                senha.
              </p>
              <Button asChild className="w-full">
                <Link to="/login">Ir para o login</Link>
              </Button>
            </div>
          ) : (
            <form className="space-y-4" onSubmit={handleSubmit}>
              <div className="space-y-2">
                <Label htmlFor="eva-first-access-otp">Código recebido no WhatsApp</Label>
                <Input
                  id="eva-first-access-otp"
                  value={otp}
                  onChange={(event) => setOtp(event.target.value)}
                  inputMode="numeric"
                  maxLength={6}
                  placeholder="6 dígitos"
                  disabled={submitting}
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="eva-first-access-cpf">CPF</Label>
                <Input
                  id="eva-first-access-cpf"
                  value={cpf}
                  onChange={(event) => setCpf(event.target.value)}
                  inputMode="numeric"
                  placeholder="Somente números"
                  disabled={submitting}
                  required
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor="eva-first-access-password">Nova senha</Label>
                <Input
                  id="eva-first-access-password"
                  type="password"
                  value={password}
                  onChange={(event) => setPassword(event.target.value)}
                  autoComplete="new-password"
                  minLength={12}
                  placeholder="Mínimo de 12 caracteres"
                  disabled={submitting}
                  required
                />
                <p className="text-xs text-muted-foreground">
                  CPF é apenas identificador; não é sua senha.
                </p>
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
                  <MessageCircle className="size-4" />
                )}
                {submitting ? "Solicitando..." : "Continuar com segurança"}
              </Button>
            </form>
          )}

          <p className="text-center text-xs leading-5 text-muted-foreground">
            Nenhum dado sensível é solicitado nesta etapa. A conta e a senha só serão criadas depois
            da validação no portal.
          </p>
        </div>
      </GlassCard>
    </div>
  );
}
