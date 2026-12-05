import { useEffect, useState } from "react";
import { HeartPulse, Phone } from "lucide-react";
import "./patient-tokens.css";
import "./patient-public.css";
import { MOBIMEDICAL_REGISTRATION_URL } from "@/lib/mobimedical-contact";
import { PATIENT_PUBLIC_PLANS_API_PATH } from "@/lib/patient-host";
import {
  parsePatientPublicPlans,
  patientPublicPlanCards,
  patientSignupHref,
  type PatientPublicPlan,
} from "@/lib/patient-public-plans";
import { PATIENT_PRIVACY_POLICY_PATH } from "@/lib/patient-privacy-policy";
import { PATIENT_TERMS_OF_USE_PATH } from "@/lib/patient-terms-of-use";

type Load =
  | { state: "loading" }
  | { state: "ready"; plans: PatientPublicPlan[]; noindex: boolean }
  | { state: "error" };

const TITLE = "Planos MobiMedical — telemedicina 24 horas | Portal do paciente";
const DESCRIPTION =
  "Pronto atendimento por vídeo com médico, 24 horas. Primeira consulta grátis, sem taxa de adesão. Planos Individual, Duplo, Familiar e Empresa.";

/** Sets one <meta name=...> and returns a function that puts the old value back. */
function setMeta(name: string, content: string) {
  let tag = document.head.querySelector<HTMLMetaElement>(`meta[name="${name}"]`);
  const created = !tag;
  const previous = tag?.content ?? null;
  if (!tag) {
    tag = document.createElement("meta");
    tag.name = name;
    document.head.appendChild(tag);
  }
  tag.content = content;
  return () => {
    if (created) tag?.remove();
    else if (tag && previous !== null) tag.content = previous;
  };
}

/**
 * Public page at `/` and `/planos` on the patient host, before any login.
 * Prices come from the approved catalogue (server route), never from this file.
 */
export function PatientPublicPlansPage() {
  const [load, setLoad] = useState<Load>({ state: "loading" });
  const [attempt, setAttempt] = useState(0);

  useEffect(() => {
    const controller = new AbortController();
    setLoad({ state: "loading" });
    fetch(PATIENT_PUBLIC_PLANS_API_PATH, {
      credentials: "omit",
      headers: { accept: "application/json" },
      signal: controller.signal,
    })
      .then(async (response) => {
        if (!response.ok) throw new Error("plans_unavailable");
        const body = (await response.json()) as { noindex?: unknown };
        setLoad({
          state: "ready",
          plans: parsePatientPublicPlans(body),
          noindex: body.noindex === true,
        });
      })
      .catch(() => {
        if (!controller.signal.aborted) setLoad({ state: "error" });
      });
    return () => controller.abort();
  }, [attempt]);

  useEffect(() => {
    const previousTitle = document.title;
    document.title = TITLE;
    const restore = [setMeta("description", DESCRIPTION)];
    return () => {
      document.title = previousTitle;
      restore.forEach((undo) => undo());
    };
  }, []);

  const noindex = load.state === "ready" && load.noindex;
  useEffect(() => {
    if (!noindex) return;
    return setMeta("robots", "noindex");
  }, [noindex]);

  const cards = load.state === "ready" ? patientPublicPlanCards(load.plans) : [];
  // Same light/dark preference as the portal; light when unavailable.
  const [dark, setDark] = useState(false);
  useEffect(() => {
    try {
      setDark(window.localStorage.getItem("mobimedical-patient-theme") === "dark");
    } catch {
      /* Preference storage may be unavailable. */
    }
  }, []);

  return (
    <div className={`patient-public ${dark ? "patient-dark" : "patient-light"}`}>
      <header className="patient-public-top">
        <a className="patient-public-brand" href="/planos" aria-label="MobiMedical — planos">
          <img
            src={
              dark ? "/brand/mobimedical/logo-full-dark.png" : "/brand/mobimedical/logo-full.png"
            }
            alt="MobiMedical — Saúde Digital, Cuidado Real"
            width={1904}
            height={372}
          />
        </a>
      </header>
      <main className="patient-public-main">
        <header className="patient-public-hero">
          <p className="patient-public-kicker">MobiMedical · Portal do paciente</p>
          <h1>Médico por vídeo, 24 horas, quando você precisar</h1>
          <p className="patient-public-lead">
            Pronto atendimento por telemedicina para você, sua família ou sua empresa. Escolha o
            plano, crie seu acesso com CPF e WhatsApp e pague por PIX.
          </p>
          <div className="patient-public-actions">
            <a className="patient-public-button patient-public-button-light" href="/login">
              Entrar ou criar meu acesso
            </a>
          </div>
          <p className="patient-public-hero-note">
            <Phone aria-hidden="true" />
            <span>
              <strong>Emergência?</strong> Ligue 192.
            </span>
          </p>
        </header>

        <section aria-labelledby="patient-free-visit-title" className="patient-public-callout">
          <span className="patient-public-icon" aria-hidden="true">
            <HeartPulse />
          </span>
          <div>
            <h2 id="patient-free-visit-title">A primeira consulta é grátis</h2>
            <p>
              Crie seu acesso e faça uma consulta de pronto atendimento sem pagar nada. Depois, se
              gostar, escolha o plano. Não há taxa de adesão.
            </p>
          </div>
        </section>

        <section aria-labelledby="patient-plans-title" className="patient-public-section">
          <h2 id="patient-plans-title">Planos</h2>
          {load.state === "loading" ? (
            <div className="patient-public-plans" aria-hidden="false">
              <p role="status" aria-live="polite" className="patient-public-visually-hidden">
                Carregando os planos…
              </p>
              {[0, 1, 2, 3].map((index) => (
                <span key={index} className="patient-public-plan patient-public-skeleton" />
              ))}
            </div>
          ) : load.state === "error" || cards.length === 0 ? (
            <div role="alert" className="patient-public-error">
              <p>
                {load.state === "error"
                  ? "Não foi possível carregar os preços agora."
                  : "Os planos estão sendo atualizados neste momento."}{" "}
                Tente de novo em alguns minutos ou fale com a equipe pelo WhatsApp.
              </p>
              <div className="patient-public-actions">
                {load.state === "error" ? (
                  <button
                    type="button"
                    className="patient-public-button patient-public-button-outline"
                    onClick={() => setAttempt((value) => value + 1)}
                  >
                    Tentar de novo
                  </button>
                ) : null}
                <a
                  className="patient-public-button patient-public-button-outline"
                  href={MOBIMEDICAL_REGISTRATION_URL}
                  target="_blank"
                  rel="noopener noreferrer"
                >
                  Falar com a equipe no WhatsApp
                </a>
              </div>
            </div>
          ) : (
            <ul className="patient-public-plans" aria-label="Planos disponíveis">
              {cards.map((card) => (
                <li
                  key={card.planCode}
                  className="patient-public-plan"
                  aria-labelledby={`patient-plan-${card.planCode}`}
                >
                  <h3 id={`patient-plan-${card.planCode}`}>{card.name}</h3>
                  <p className="patient-public-price">{card.priceLabel}</p>
                  <p className="patient-public-detail">
                    <strong>{card.lives}.</strong> {card.detail}
                  </p>
                  {card.extra ? <p className="patient-public-extra">{card.extra}</p> : null}
                  <a
                    className="patient-public-button"
                    href={patientSignupHref(card.planCode)}
                    aria-label={`Começar com a consulta grátis no plano ${card.name}`}
                  >
                    Começar com a consulta grátis
                  </a>
                </li>
              ))}
            </ul>
          )}
        </section>

        <section aria-labelledby="patient-plan-rules-title" className="patient-public-section">
          <h2 id="patient-plan-rules-title">Como funciona o pagamento</h2>
          <ul className="patient-public-rules">
            <li>Sem taxa de adesão.</li>
            <li>
              Pagamento antecipado por PIX: você paga o mês e usa durante o período pago. Se o
              pagamento não for feito, o acesso é suspenso no dia em que o período pago termina.
            </li>
            <li>Fidelidade de 12 meses.</li>
            <li>
              Se cancelar antes dos 12 meses, há multa de 30% sobre a mensalidade dos meses que
              faltam.
            </li>
            <li>
              Pessoa física pode desistir em até 7 dias depois da ativação, sem multa: o acesso
              termina na hora e o valor pago é devolvido.
            </li>
            <li>No plano Empresa, a cobrança sai no CNPJ e cada vida custa o mesmo valor.</li>
          </ul>
        </section>

        <footer className="patient-public-footer">
          <a href={PATIENT_PRIVACY_POLICY_PATH}>Política de Privacidade</a>
          <a href={PATIENT_TERMS_OF_USE_PATH}>Termos de Uso</a>
          <a href={MOBIMEDICAL_REGISTRATION_URL} target="_blank" rel="noopener noreferrer">
            Dúvidas? Fale com a equipe no WhatsApp
          </a>
        </footer>
      </main>
    </div>
  );
}
