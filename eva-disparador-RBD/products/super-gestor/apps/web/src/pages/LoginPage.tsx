import { useEffect, useState, type FormEvent } from "react";
import { Navigate, useLocation, useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { useAuth } from "../auth/AuthProvider";
import { BrandMark } from "../components/BrandMark";
import { Button, Card, Field } from "../components/ui";
import { documentTitle, loginTagline } from "../config/branding";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import { setPasswordRedirectUrl } from "../lib/password-policy";
import { supabase } from "../lib/supabase";

const RESET_COOLDOWN_MS = 60_000;

export function LoginPage() {
  const { user, signIn } = useAuth();
  const { tenant, hasModule } = useTenantRuntime();
  const { branding } = tenant;
  const navigate = useNavigate();
  const location = useLocation();
  const [email, setEmail] = useState(env.useMocks ? "demo@yatta.com.br" : "");
  const [password, setPassword] = useState(env.useMocks ? "demo" : "");
  const [submitting, setSubmitting] = useState(false);
  const [sendingReset, setSendingReset] = useState(false);
  const showTestNotice = !env.useMocks && tenant.product.releaseChannel !== "stable";
  const noticeId = env.useMocks || showTestNotice ? "login-access-notice" : undefined;

  useEffect(() => {
    document.title = documentTitle(branding, "Entrar");
  }, [branding]);

  // Na demonstração a tela de login sempre abre (inclusive depois de "Sair"),
  // para apresentar o acesso; com Supabase, quem já está logado vai ao Início.
  if (user && !env.useMocks) return <Navigate to="/" replace />;

  async function requestReset() {
    const target = email.trim();
    if (!target) {
      toast.error("Informe o seu e-mail para receber o link.");
      return;
    }
    setSendingReset(true);
    let rateLimited = false;
    try {
      const { error } = await supabase.auth.resetPasswordForEmail(target, {
        redirectTo: setPasswordRedirectUrl(window.location.origin),
      });
      if (error) {
        rateLimited = error.status === 429;
        console.warn("password reset:", error.message);
      }
    } catch (error) {
      console.warn("password reset:", error);
    } finally {
      // Segura o botão por um minuto para não estourar o limite de e-mails.
      window.setTimeout(() => setSendingReset(false), RESET_COOLDOWN_MS);
    }
    if (rateLimited) {
      toast.error("Muitos pedidos seguidos. Tente de novo em alguns minutos.");
      return;
    }
    // Mesma resposta exista ou não a conta.
    toast.success("Se este e-mail tiver acesso, você vai receber um link para criar a senha.");
  }

  async function submit(event: FormEvent) {
    event.preventDefault();
    setSubmitting(true);
    try {
      await signIn(email, password);
      const target =
        (location.state as { from?: { pathname?: string } } | null)?.from?.pathname ?? "/";
      navigate(target, { replace: true });
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Não foi possível entrar.");
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div className="public-page login-page">
      <Card className="login-card">
        <form onSubmit={(event) => void submit(event)}>
          <div className="login-brand">
            <BrandMark branding={branding} size="large" />
            <div>
              <h1>{branding.shortName}</h1>
              <span>{branding.productName}</span>
            </div>
          </div>
          <p className="login-tagline">{loginTagline(hasModule)}</p>
          {env.useMocks && (
            <>
              <div className="demo-warning" id={noticeId} role="status">
                Ambiente de demonstração segura. Este acesso é fictício e não cria uma conta real.
                Não use dados pessoais ou senhas reais.
              </div>
              <p className="muted-text">Acesso sugerido: demo@yatta.com.br · senha demo</p>
            </>
          )}
          {showTestNotice && (
            <p className="muted-text" id={noticeId}>
              Ambiente de testes de {branding.shortName}. Use o acesso fornecido pela equipe.
            </p>
          )}
          <div className="form-section login-form">
            <Field label={env.useMocks ? "E-mail de demonstração" : "E-mail"}>
              <input
                aria-describedby={noticeId}
                autoComplete="username"
                value={email}
                onChange={(event) => setEmail(event.target.value)}
                type="email"
              />
            </Field>
            <Field label="Senha">
              <input
                aria-describedby={noticeId}
                autoComplete="current-password"
                value={password}
                onChange={(event) => setPassword(event.target.value)}
                type="password"
              />
            </Field>
            <Button disabled={submitting || !email.trim() || !password} type="submit">
              {submitting ? "Entrando…" : "Entrar"}
            </Button>
            {!env.useMocks && (
              <button
                className="button button-ghost"
                disabled={sendingReset}
                onClick={() => void requestReset()}
                type="button"
              >
                {sendingReset ? "Link solicitado" : "Esqueci minha senha"}
              </button>
            )}
          </div>
          <p className="login-footer">Uma solução Yatta Tecnologia</p>
        </form>
      </Card>
    </div>
  );
}
