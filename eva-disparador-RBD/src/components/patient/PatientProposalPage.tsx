import { useCallback, useEffect, useId, useState } from "react";
import { useNavigate, useParams } from "react-router-dom";
import { CheckCircle2, Clock, Gift, MessageCircle, ShieldCheck } from "lucide-react";
import "./patient-tokens.css";
import "./patient-public.css";
import "./patient-proposal.css";
import { usePatientAuth } from "@/hooks/usePatientAuth";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { PATIENT_PUBLIC_PROPOSAL_API_PATH } from "@/lib/patient-host";
import { PATIENT_TERMS_OF_USE } from "@/lib/patient-terms-of-use";
import {
  PROPOSAL_TOKEN,
  formatProposalCents,
  formatProposalDate,
  parsePatientProposalView,
  proposalAcceptErrorMessage,
  proposalQuestionsUrl,
  rememberPendingProposal,
  type PatientProposalView,
} from "@/lib/patient-proposal";

type Load =
  | { state: "loading" }
  | { state: "ready"; view: PatientProposalView }
  | { state: "error" };

/** Lê a proposta pelo servidor do portal (sem login, só o que o banco deixa ver). */
export async function loadPatientProposal(
  token: string,
  fetchImpl: typeof fetch = fetch,
): Promise<PatientProposalView | null> {
  const response = await fetchImpl(PATIENT_PUBLIC_PROPOSAL_API_PATH, {
    method: "POST",
    credentials: "omit",
    cache: "no-store",
    headers: { "content-type": "application/json", accept: "application/json" },
    body: JSON.stringify({ token }),
  });
  if (response.status === 404) return { state: "NOT_FOUND" };
  if (!response.ok) return null;
  return parsePatientProposalView(await response.json());
}

/**
 * /proposta/:token no portal do paciente (F50-P). Sem login mostra a proposta; para aceitar, a
 * pessoa confirma a identidade com o login que o portal já tem (CPF + código pelo WhatsApp) e
 * volta para cá. Depois do aceite, o pagamento segue na aba Financeiro, pelo fluxo de sempre.
 */
export function PatientProposalPage() {
  const { token = "" } = useParams();
  const navigate = useNavigate();
  const auth = usePatientAuth();
  const checkboxId = useId();
  const [load, setLoad] = useState<Load>({ state: "loading" });
  const [attempt, setAttempt] = useState(0);
  const [agreed, setAgreed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [done, setDone] = useState(false);
  const signedIn = auth?.session.state === "authenticated" && Boolean(auth.session.pinConfigured);

  useEffect(() => {
    let active = true;
    setLoad({ state: "loading" });
    if (!PROPOSAL_TOKEN.test(token)) {
      setLoad({ state: "ready", view: { state: "NOT_FOUND" } });
      return;
    }
    loadPatientProposal(token)
      .then((view) => {
        if (active) setLoad(view ? { state: "ready", view } : { state: "error" });
      })
      .catch(() => {
        if (active) setLoad({ state: "error" });
      });
    return () => {
      active = false;
    };
  }, [token, attempt]);

  useEffect(() => {
    const previous = document.title;
    document.title = "Sua proposta MobiMedical";
    return () => {
      document.title = previous;
    };
  }, []);

  const view = load.state === "ready" ? load.view : null;
  const content = view?.content;

  const accept = useCallback(async () => {
    if (!view?.contentSha256 || !agreed || busy) return;
    if (!signedIn) {
      // Confirmação de identidade: o login do portal (CPF + código pelo WhatsApp ou PIN).
      rememberPendingProposal(token);
      navigate("/login");
      return;
    }
    setBusy(true);
    setError("");
    try {
      await patientAuthRequest("/proposal/accept", {
        token,
        contentSha256: view.contentSha256,
        termsVersionId: PATIENT_TERMS_OF_USE.versionId,
        accepted: true,
      });
      setDone(true);
    } catch (failure) {
      setError(proposalAcceptErrorMessage(failure instanceof Error ? failure.message : "unknown"));
    } finally {
      setBusy(false);
    }
  }, [agreed, busy, navigate, signedIn, token, view]);

  const questionsUrl = proposalQuestionsUrl(view?.supportWhatsapp);

  return (
    <div className="patient-public patient-light patient-proposal">
      <header className="patient-public-top">
        <span className="patient-public-brand">
          <img
            src="/brand/mobimedical/logo-full.png"
            alt="MobiMedical — Saúde Digital, Cuidado Real"
            width={1904}
            height={372}
          />
        </span>
      </header>
      <main className="patient-public-main">
        {load.state === "loading" ? (
          <div className="patient-proposal-card">
            <p role="status" aria-live="polite" className="patient-public-visually-hidden">
              Carregando sua proposta…
            </p>
            <span className="patient-public-plan patient-public-skeleton" />
            <span className="patient-public-plan patient-public-skeleton" />
          </div>
        ) : load.state === "error" ? (
          <section role="alert" className="patient-public-error">
            <p>Não foi possível abrir a proposta agora. Tente novamente em instantes.</p>
            <div className="patient-public-actions">
              <button
                type="button"
                className="patient-public-button patient-public-button-outline"
                onClick={() => setAttempt((value) => value + 1)}
              >
                Tentar novamente
              </button>
              <a
                className="patient-public-button patient-public-button-outline"
                href={questionsUrl}
                target="_blank"
                rel="noopener noreferrer"
              >
                Falar com a equipe no WhatsApp
              </a>
            </div>
          </section>
        ) : view?.state === "NOT_FOUND" || !content ? (
          <ProposalNotice
            title="Proposta não encontrada"
            text="Este link não é válido. Peça um novo link para quem te atendeu."
            questionsUrl={questionsUrl}
          />
        ) : (
          <>
            <header className="patient-public-hero patient-proposal-hero">
              <p className="patient-public-kicker">Proposta MobiMedical</p>
              <h1>{content.firstName ? `Proposta para ${content.firstName}` : "Sua proposta"}</h1>
              <p className="patient-public-lead">
                Plano {content.planLabel} · {content.lives} {content.lives === 1 ? "vida" : "vidas"}
              </p>
              <p className="patient-proposal-price" aria-label="Valor mensal">
                {formatProposalCents(content.monthlyAmountCents)}
                <span>/mês</span>
              </p>
              {content.customerKind === "COMPANY" && content.unitAmountCents ? (
                <p className="patient-public-lead">
                  {formatProposalCents(content.unitAmountCents)} por vida
                </p>
              ) : null}
            </header>

            <ProposalStateBanner view={view} />

            <section className="patient-public-section" aria-labelledby="proposal-lives">
              <h2 id="proposal-lives">Quem está no plano</h2>
              <ul className="patient-proposal-list">
                {content.livesList.map((life, index) => (
                  <li key={`${life.role}-${index}`}>
                    <strong>{life.role}</strong>
                    {life.firstName ? `: ${life.firstName}` : ""}
                  </li>
                ))}
                {content.lives > content.livesList.length ? (
                  <li className="patient-proposal-muted">
                    {content.lives - content.livesList.length}{" "}
                    {content.lives - content.livesList.length === 1
                      ? "vida a cadastrar"
                      : "vidas a cadastrar"}{" "}
                    depois do pagamento
                  </li>
                ) : null}
              </ul>
              {content.holderCpfMasked ? (
                <p className="patient-proposal-muted">CPF do titular: {content.holderCpfMasked}</p>
              ) : null}
              {content.company ? (
                <p className="patient-proposal-muted">
                  Empresa: {content.company.legalName} · CNPJ {content.company.cnpjMasked}
                </p>
              ) : null}
            </section>

            {content.included.description || content.included.items.length > 0 ? (
              <section className="patient-public-section" aria-labelledby="proposal-included">
                <h2 id="proposal-included">O que está incluso</h2>
                {content.included.description ? <p>{content.included.description}</p> : null}
                {content.included.items.length > 0 ? (
                  <ul className="patient-public-rules">
                    {content.included.items.map((item) => (
                      <li key={item}>{item}</li>
                    ))}
                  </ul>
                ) : null}
              </section>
            ) : null}

            <section className="patient-public-callout" aria-labelledby="proposal-free">
              <span className="patient-public-icon" aria-hidden="true">
                <Gift />
              </span>
              <div>
                <h2 id="proposal-free">Condições</h2>
                <ul className="patient-public-rules">
                  {content.rules.items.map((item) => (
                    <li key={item.key}>{item.text}</li>
                  ))}
                </ul>
              </div>
            </section>

            <section className="patient-public-section" aria-labelledby="proposal-details">
              <h2 id="proposal-details">Detalhes</h2>
              <dl className="patient-proposal-details">
                {content.validUntil ? (
                  <>
                    <dt>Válida até</dt>
                    <dd>{formatProposalDate(content.validUntil)}</dd>
                  </>
                ) : null}
                <dt>Quem te atendeu</dt>
                <dd>
                  {content.attendedBy.kind === "EVA"
                    ? "Eva, assistente da MobiMedical"
                    : (content.attendedBy.firstName ?? "Equipe MobiMedical")}
                </dd>
                {content.billingAccount ? (
                  <>
                    <dt>Quem cobra</dt>
                    <dd>
                      {content.billingAccount.legalName} · CNPJ {content.billingAccount.cnpj}
                    </dd>
                  </>
                ) : null}
              </dl>
            </section>

            {view.state === "OPEN" ? (
              done ? (
                <section className="patient-proposal-done" role="status" aria-live="polite">
                  <CheckCircle2 aria-hidden="true" />
                  <div>
                    <h2>Proposta aceita</h2>
                    <p>Agora é só pagar na aba Financeiro do portal.</p>
                    <a className="patient-public-button" href="/cliente/saude">
                      Ir para o pagamento
                    </a>
                  </div>
                </section>
              ) : (
                <section className="patient-proposal-accept" aria-labelledby="proposal-accept">
                  <h2 id="proposal-accept">Aceite</h2>
                  <label className="patient-proposal-check" htmlFor={checkboxId}>
                    <input
                      id={checkboxId}
                      type="checkbox"
                      checked={agreed}
                      onChange={(event) => setAgreed(event.target.checked)}
                    />
                    <span>
                      Li e aceito os{" "}
                      <a href={content.termsPath} target="_blank" rel="noopener noreferrer">
                        Termos de Uso
                      </a>{" "}
                      e as condições desta proposta.
                    </span>
                  </label>
                  {!signedIn ? (
                    <p className="patient-proposal-muted">
                      <ShieldCheck aria-hidden="true" /> Para sua segurança, ao aceitar você entra
                      no portal com seu CPF e o código que chega no seu WhatsApp.
                    </p>
                  ) : null}
                  {error ? (
                    <p role="alert" className="patient-proposal-error">
                      {error}
                    </p>
                  ) : null}
                  <div className="patient-public-actions">
                    <button
                      type="button"
                      className="patient-public-button"
                      disabled={!agreed || busy}
                      onClick={() => void accept()}
                    >
                      {busy ? "Registrando…" : "Aceitar e pagar"}
                    </button>
                    <a
                      className="patient-public-button patient-public-button-outline"
                      href={questionsUrl}
                      target="_blank"
                      rel="noopener noreferrer"
                    >
                      <MessageCircle aria-hidden="true" /> Tenho dúvidas
                    </a>
                  </div>
                </section>
              )
            ) : (
              <div className="patient-public-actions">
                <a
                  className="patient-public-button patient-public-button-outline"
                  href={questionsUrl}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  <MessageCircle aria-hidden="true" /> Tenho dúvidas
                </a>
              </div>
            )}
          </>
        )}
        <footer className="patient-public-footer">
          <a href="/privacidade">Política de Privacidade</a>
          <a href="/termos">Termos de Uso</a>
        </footer>
      </main>
    </div>
  );
}

function ProposalStateBanner({ view }: { view: PatientProposalView }) {
  if (view.state === "OPEN") return null;
  const map: Record<string, { title: string; text: string }> = {
    ACCEPTED: {
      title: "Proposta aceita",
      text: "Falta só o pagamento, na aba Financeiro do portal.",
    },
    PAID: { title: "Proposta paga", text: "Seu plano está ativo. Bom cuidado!" },
    EXPIRED: {
      title: "Proposta vencida",
      text: "A validade desta proposta terminou. Fale com a gente para receber uma nova.",
    },
    SUPERSEDED: {
      title: "Proposta atualizada",
      text: "Esta proposta foi alterada depois do envio. Veja a versão nova.",
    },
    REVOKED: {
      title: "Proposta cancelada",
      text: "Esta proposta não está mais disponível. Fale com a gente se tiver dúvidas.",
    },
  };
  const info = map[view.state];
  if (!info) return null;
  return (
    <section className="patient-proposal-state" role="status">
      <Clock aria-hidden="true" />
      <div>
        <h2>{info.title}</h2>
        <p>{info.text}</p>
        {view.state === "SUPERSEDED" && view.nextToken ? (
          <a className="patient-public-button" href={`/proposta/${view.nextToken}`}>
            Ver a proposta atualizada
          </a>
        ) : null}
        {view.state === "ACCEPTED" ? (
          <a className="patient-public-button" href="/cliente/saude">
            Ir para o pagamento
          </a>
        ) : null}
      </div>
    </section>
  );
}

function ProposalNotice({
  title,
  text,
  questionsUrl,
}: {
  title: string;
  text: string;
  questionsUrl: string;
}) {
  return (
    <section className="patient-proposal-state" role="status">
      <Clock aria-hidden="true" />
      <div>
        <h1>{title}</h1>
        <p>{text}</p>
        <a
          className="patient-public-button patient-public-button-outline"
          href={questionsUrl}
          target="_blank"
          rel="noopener noreferrer"
        >
          Falar com a equipe no WhatsApp
        </a>
      </div>
    </section>
  );
}
