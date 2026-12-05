import { useEffect, useState, type FormEvent } from "react";
import { Link, useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { useAuth } from "../auth/AuthProvider";
import { BrandMark } from "../components/BrandMark";
import { Button, Card, Field } from "../components/ui";
import { documentTitle } from "../config/branding";
import { useTenantRuntime } from "../config/TenantRuntime";
import { env } from "../lib/env";
import {
  ACCEPT_MODE,
  MIN_PASSWORD_LENGTH,
  RESET_REQUEST_MESSAGE,
  acceptStaffInvitation,
  loadMyStaffInvitations,
  parseAuthRedirect,
  requestPasswordReset,
  sessionFromEmailLink,
  updateOwnPassword,
  validateEmail,
  validateNewPassword,
  type MyStaffInvitation,
} from "../lib/staff-access";

function formatDate(value: string): string {
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? "—" : date.toLocaleDateString("pt-BR");
}

/** Convites pendentes da própria pessoa (conta que já existia), com o botão de aceite. */
function AceitarConvites() {
  const navigate = useNavigate();
  const [invitations, setInvitations] = useState<MyStaffInvitation[] | null>(null);
  const [loadError, setLoadError] = useState<string>();
  const [accepting, setAccepting] = useState<string>();

  useEffect(() => {
    let active = true;
    loadMyStaffInvitations()
      .then((items) => {
        if (active) setInvitations(items);
      })
      .catch((error: unknown) => {
        if (active) {
          setLoadError(error instanceof Error ? error.message : "Não foi possível carregar.");
        }
      });
    return () => {
      active = false;
    };
  }, []);

  async function accept(invitation: MyStaffInvitation) {
    setAccepting(invitation.invitationId);
    try {
      await acceptStaffInvitation(invitation.invitationId);
      toast.success(
        env.useMocks
          ? "Convite aceito só nesta demonstração."
          : `Convite aceito. Você agora faz parte de ${invitation.organizationName}.`,
      );
      navigate("/", { replace: true });
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Não foi possível aceitar o convite.");
    } finally {
      setAccepting(undefined);
    }
  }

  if (loadError) {
    return (
      <p className="field-error" role="alert">
        {loadError}
      </p>
    );
  }
  if (!invitations) {
    return (
      <p className="muted-text" role="status">
        Carregando o seu convite…
      </p>
    );
  }
  if (invitations.length === 0) {
    return (
      <p className="muted-text" role="status">
        Não há convite pendente para o seu e-mail. Ele pode ter vencido, sido cancelado ou já ter
        sido aceito. Se precisar, peça um convite novo ao administrador.
      </p>
    );
  }
  return (
    <div className="form-section login-form">
      <p className="muted-text">
        Confira o convite. Você só entra na equipe da empresa se clicar em aceitar.
      </p>
      {invitations.map((invitation) => (
        <div key={invitation.invitationId} className="form-section">
          <p>
            <strong>{invitation.organizationName}</strong>
            {invitation.roleName ? ` — papel: ${invitation.roleName}` : ""}
            <br />
            <span className="muted-text">Vale até {formatDate(invitation.expiresAt)}</span>
          </p>
          <Button
            type="button"
            disabled={Boolean(accepting)}
            onClick={() => void accept(invitation)}
          >
            {accepting === invitation.invitationId ? "Aceitando…" : "Aceitar convite"}
          </Button>
        </div>
      ))}
    </div>
  );
}

/**
 * Criar senha depois do convite (link do e-mail), "Esqueci minha senha" e
 * aceite de convite por quem já tinha conta.
 *
 * - Sem sessão: pede o e-mail e manda o link (resetPasswordForEmail). A resposta
 *   é sempre a mesma, tenha ou não conta com aquele e-mail.
 * - Sessão aberta há pouco por um link do e-mail (amr do token): pede a senha
 *   nova duas vezes e grava com updateUser.
 * - Sessão comum (entrou com senha): não troca a senha sem a atual; oferece o
 *   link por e-mail.
 * - ?modo=aceitar: mostra os convites pendentes do próprio e-mail e o aceite.
 */
export function DefinirSenhaPage() {
  const { user, session, loading } = useAuth();
  const { tenant } = useTenantRuntime();
  const { branding } = tenant;
  const navigate = useNavigate();
  // Lido na primeira renderização: o cliente do Supabase limpa o endereço depois.
  const [redirect] = useState(() =>
    typeof window === "undefined"
      ? { type: null, error: null }
      : parseAuthRedirect(window.location.hash, window.location.search),
  );
  const [email, setEmail] = useState("");
  const [emailError, setEmailError] = useState<string>();
  const [requestSent, setRequestSent] = useState(false);
  const [password, setPassword] = useState("");
  const [confirmation, setConfirmation] = useState("");
  const [passwordError, setPasswordError] = useState<string>();
  const [submitting, setSubmitting] = useState(false);

  // "Esqueci minha senha" do login abre direto o pedido do link; o link de
  // aceite (conta que já existia) abre a lista de convites.
  const [mode] = useState(() =>
    typeof window === "undefined" ? null : new URLSearchParams(window.location.search).get("modo"),
  );
  const forgotMode = mode === "esqueci";
  const acceptMode = mode === ACCEPT_MODE;
  // Em demonstração não há token; fora dela, só sessão aberta pelo link.
  const fromEmailLink = env.useMocks || sessionFromEmailLink(session?.access_token);
  const loggedIn = Boolean(user) && !redirect.error && !forgotMode && !acceptMode;
  const settingPassword = loggedIn && fromEmailLink;
  const heading = acceptMode
    ? "Aceitar convite"
    : settingPassword
      ? redirect.type === "invite"
        ? "Criar sua senha"
        : "Definir senha nova"
      : loggedIn
        ? "Trocar senha"
        : "Esqueci minha senha";

  useEffect(() => {
    document.title = documentTitle(branding, heading);
  }, [branding, heading]);

  async function sendLink(target: string) {
    setSubmitting(true);
    try {
      await requestPasswordReset(target, window.location.origin);
      setRequestSent(true);
    } catch (requestError) {
      toast.error(
        requestError instanceof Error ? requestError.message : "Não foi possível enviar o link.",
      );
    } finally {
      setSubmitting(false);
    }
  }

  async function submitRequest(event: FormEvent) {
    event.preventDefault();
    const error = validateEmail(email);
    setEmailError(error);
    if (error) return;
    await sendLink(email);
  }

  async function submitPassword(event: FormEvent) {
    event.preventDefault();
    const error = validateNewPassword(password, confirmation, user?.email);
    setPasswordError(error);
    if (error) return;
    setSubmitting(true);
    try {
      await updateOwnPassword(password);
      setPassword("");
      setConfirmation("");
      toast.success(
        env.useMocks
          ? "Senha salva só nesta demonstração."
          : "Senha salva. Use-a nos próximos acessos.",
      );
      navigate("/", { replace: true });
    } catch (saveError) {
      setPasswordError(
        saveError instanceof Error ? saveError.message : "Não foi possível salvar a senha.",
      );
    } finally {
      setSubmitting(false);
    }
  }

  function content() {
    if (loading) {
      return (
        <p className="muted-text" role="status">
          Validando o link…
        </p>
      );
    }
    if (acceptMode) {
      if (user && !redirect.error) return <AceitarConvites />;
      return (
        <p className="muted-text" role="status">
          Para aceitar o convite, abra de novo o link que chegou no seu e-mail. Se o link venceu,
          peça ao administrador um convite novo.
        </p>
      );
    }
    if (requestSent) {
      return (
        <div className="form-section login-form">
          <p role="status">{RESET_REQUEST_MESSAGE}</p>
          <Button variant="secondary" type="button" onClick={() => setRequestSent(false)}>
            Enviar de novo
          </Button>
        </div>
      );
    }
    if (settingPassword) {
      return (
        <form onSubmit={(event) => void submitPassword(event)} noValidate>
          <p className="muted-text">
            {user?.email ? `Acesso de ${user.email}. ` : ""}A senha precisa ter pelo menos{" "}
            {MIN_PASSWORD_LENGTH} caracteres, com letras e números.
          </p>
          <div className="form-section login-form">
            <Field label="Senha nova">
              <input
                autoComplete="new-password"
                type="password"
                value={password}
                aria-invalid={Boolean(passwordError)}
                onChange={(event) => {
                  setPassword(event.target.value);
                  setPasswordError(undefined);
                }}
              />
            </Field>
            <Field label="Repita a senha nova" error={passwordError}>
              <input
                autoComplete="new-password"
                type="password"
                value={confirmation}
                aria-invalid={Boolean(passwordError)}
                onChange={(event) => {
                  setConfirmation(event.target.value);
                  setPasswordError(undefined);
                }}
              />
            </Field>
            <Button disabled={submitting || !password || !confirmation} type="submit">
              {submitting ? "Salvando…" : "Salvar senha"}
            </Button>
          </div>
        </form>
      );
    }
    if (loggedIn && user?.email) {
      const ownEmail = user.email;
      return (
        <div className="form-section login-form">
          <p className="muted-text">
            Por segurança, a senha só é trocada pelo link enviado ao seu e-mail ({ownEmail}). O link
            vale por pouco tempo.
          </p>
          <Button type="button" disabled={submitting} onClick={() => void sendLink(ownEmail)}>
            {submitting ? "Enviando…" : "Enviar link para o meu e-mail"}
          </Button>
        </div>
      );
    }
    return (
      <form onSubmit={(event) => void submitRequest(event)} noValidate>
        <p className="muted-text">
          Informe o e-mail que você usa para entrar. Vamos mandar um link para criar uma senha nova.
        </p>
        <div className="form-section login-form">
          <Field label="E-mail" error={emailError}>
            <input
              autoComplete="username"
              type="email"
              value={email}
              aria-invalid={Boolean(emailError)}
              onChange={(event) => {
                setEmail(event.target.value);
                setEmailError(undefined);
              }}
            />
          </Field>
          <Button disabled={submitting || !email.trim()} type="submit">
            {submitting ? "Enviando…" : "Enviar link"}
          </Button>
        </div>
      </form>
    );
  }

  return (
    <div className="public-page login-page">
      <Card className="login-card">
        <div className="login-brand">
          <BrandMark branding={branding} size="large" />
          <div>
            <h1>{branding.shortName}</h1>
            <span>{branding.productName}</span>
          </div>
        </div>
        <h2>{heading}</h2>
        {env.useMocks && (
          <div className="demo-warning" role="status">
            Ambiente de demonstração. Nenhum e-mail é enviado e nenhuma senha é gravada.
          </div>
        )}
        {redirect.error && (
          <p className="field-error" role="alert">
            {redirect.error}
          </p>
        )}
        {content()}
        <p className="login-footer">
          <Link to="/login">Voltar para o login</Link>
        </p>
      </Card>
    </div>
  );
}
