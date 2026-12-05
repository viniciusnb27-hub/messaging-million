import { useEffect, useState, type ReactNode } from "react";
import { Phone, ShieldCheck, Video } from "lucide-react";
import "./patient-tokens.css";
import "./patient-auth.css";

const THEME_KEY = "mobimedical-patient-theme";

/** Reads the portal's own light/dark preference; light when unavailable. */
function usePatientThemePreference() {
  const [dark, setDark] = useState(false);
  useEffect(() => {
    try {
      setDark(window.localStorage.getItem(THEME_KEY) === "dark");
    } catch {
      /* Preference storage may be unavailable. */
    }
  }, []);
  return dark;
}

/**
 * Visual frame for every patient screen outside the signed-in portal: access
 * (CPF + PIN, WhatsApp code, registration), first access, legal gates and
 * pages, company request. Presentation only: it holds no state of the flow.
 */
export function PatientAuthLayout({
  children,
  wide = false,
}: {
  children: ReactNode;
  /** Long reading content (legal text, company request). */
  wide?: boolean;
}) {
  const dark = usePatientThemePreference();
  return (
    <div
      className={`patient-auth ${dark ? "patient-dark" : "patient-light"}${
        wide ? " patient-auth-wide" : ""
      }`}
    >
      <aside className="patient-auth-brand" aria-label="MobiMedical">
        <img
          className="patient-auth-brand-logo"
          src="/brand/mobimedical/logo-full-dark.png"
          alt="MobiMedical — Saúde Digital, Cuidado Real"
          width={1904}
          height={372}
        />
        <p className="patient-auth-tagline">
          Saúde Digital. <span>Cuidado Real.</span>
        </p>
        <ul className="patient-auth-trust">
          <li>
            <span aria-hidden="true">
              <Video />
            </span>
            Consulta por vídeo, de onde você estiver
          </li>
          <li>
            <span aria-hidden="true">
              <ShieldCheck />
            </span>
            Seus dados ficam protegidos no seu acesso
          </li>
          <li>
            <span aria-hidden="true">
              <Phone />
            </span>
            Emergência? Ligue 192
          </li>
        </ul>
      </aside>
      <div className="patient-auth-panel">
        <img
          className="patient-auth-logo"
          src={dark ? "/brand/mobimedical/logo-full-dark.png" : "/brand/mobimedical/logo-full.png"}
          alt="MobiMedical — Saúde Digital, Cuidado Real"
          width={1904}
          height={372}
        />
        {children}
        <p className="patient-auth-emergency">
          <Phone aria-hidden="true" />
          <span>
            <strong>Emergência?</strong> Ligue 192.
          </span>
        </p>
      </div>
    </div>
  );
}

/**
 * Frame of a legal gate (Privacy Policy, Terms of Use): its own access page,
 * or, inside the sign-up wizard (`embedded`), just the content of the step.
 */
export function PatientGateFrame({
  children,
  embedded = false,
  wide = false,
}: {
  children: ReactNode;
  embedded?: boolean;
  wide?: boolean;
}) {
  if (embedded) return <div className="patient-signup-legal">{children}</div>;
  return (
    <PatientAuthLayout wide={wide}>
      <main className="patient-auth-main">{children}</main>
    </PatientAuthLayout>
  );
}

/** Full-screen status while the session or a gate is being checked. */
export function PatientLoadingScreen({
  children,
  action,
}: {
  children: ReactNode;
  action?: ReactNode;
}) {
  const dark = usePatientThemePreference();
  return (
    <div className={`patient-auth patient-auth-loading ${dark ? "patient-dark" : "patient-light"}`}>
      <main className="patient-auth-loading-card">
        <img
          src={dark ? "/brand/mobimedical/logo-full-dark.png" : "/brand/mobimedical/logo-full.png"}
          alt="MobiMedical — Saúde Digital, Cuidado Real"
          width={1904}
          height={372}
        />
        {action ? null : <span className="patient-auth-spinner" aria-hidden="true" />}
        {children}
        {action}
      </main>
    </div>
  );
}
