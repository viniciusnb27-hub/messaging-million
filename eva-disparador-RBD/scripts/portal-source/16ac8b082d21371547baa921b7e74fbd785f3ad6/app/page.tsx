"use client";

import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import type { FormEvent } from "react";
import { Boxes, Download, KeyRound, LockKeyhole, LogOut, ShieldCheck, Sparkles, Waypoints } from "lucide-react";

type ProductIconName = "cofre" | "promo" | "api" | "gestor" | "crm" | "erp" | "clinic" | "academy";
type CentralProduct = { id: string; name: string; description: string; url: string; accessLevel: string; icon?: string };
type CentralSession = { user: { name?: string; role?: string }; products: CentralProduct[] };
type EcosystemProduct = CentralProduct & { iconName: ProductIconName; label: string };
type InstallPromptEvent = Event & { prompt: () => Promise<void>; userChoice: Promise<{ outcome: string }> };

const centralUrl = "/gestor-usuarios";

function normalizeCpf(value: string) {
  return value.replace(/\D/g, "").slice(0, 11).replace(/^(\d{3})(\d)/, "$1.$2").replace(/^(\d{3})\.(\d{3})(\d)/, "$1.$2.$3").replace(/\.(\d{3})(\d)/, ".$1-$2");
}

function productLabel(product: CentralProduct) {
  const labels: Record<string, string> = {
    gestor_clinica: "ClÃ­nica", disparador_freemobi: "EVA",
    yatta_academy: "Academy", promocao_ifood: "Marketplace", api_yatta: "APIs",
    cofre: "Cofre", fruto_proibido: "Fruto Proibido", portal_paciente: "Portal do Paciente",
    eva_pendencias: "PendÃªncias EVA", gestor_usuarios: "UsuÃ¡rios e permissÃµes",
  };
  return labels[product.id] || product.name;
}

function iconName(product: CentralProduct): ProductIconName {
  const byProduct: Record<string, ProductIconName> = { cofre: "cofre", fruto_proibido: "cofre", promocao_ifood: "promo", api_yatta: "api", disparador_freemobi: "crm", paglog_one: "erp", gestor_clinica: "clinic", portal_paciente: "clinic", yatta_academy: "academy" };
  return byProduct[product.id] || "gestor";
}

function hasLaunchUrl(product: CentralProduct) {
  try {
    const target = new URL(product.url, "https://www.yattatecnologia.com");
    return target.protocol === "https:" || target.protocol === "http:";
  } catch {
    return false;
  }
}

function ProductIcon({ icon }: { icon: ProductIconName }) {
  const size = 28;
  if (icon === "cofre") return <LockKeyhole size={size} />;
  if (icon === "promo" || icon === "academy") return <Sparkles size={size} />;
  if (icon === "api") return <Waypoints size={size} />;
  if (icon === "crm") return <Boxes size={size} />;
  if (icon === "erp") return <KeyRound size={size} />;
  return <ShieldCheck size={size} />;
}

async function centralRequest(path: string, options: RequestInit = {}) {
  const response = await fetch(centralUrl + path, {
    ...options,
    credentials: "include",
    headers: { "content-type": "application/json", ...(options.headers || {}) },
  });
  const body = await response.text();
  const data = (() => {
    try { return JSON.parse(body); } catch { return {}; }
  })();
  if (!response.ok) {
    const detail = typeof data.error === "string" ? data.error : "NÃ£o foi possÃ­vel concluir o acesso.";
    throw new Error(`${detail} (HTTP ${response.status})`);
  }
  return data;
}

export default function YattaHome() {
  const [session, setSession] = useState<CentralSession | null>(null);
  const [csrfToken, setCsrfToken] = useState("");
  const [cpf, setCpf] = useState("");
  const [password, setPassword] = useState("");
  const [loading, setLoading] = useState(true);
  const [submitting, setSubmitting] = useState(false);
  const [error, setError] = useState("");
  const [fallbackProductUrl, setFallbackProductUrl] = useState("");
  const [installPrompt, setInstallPrompt] = useState<InstallPromptEvent | null>(null);
  const [installHint, setInstallHint] = useState("");
  const autoOpenProduct = useMemo(() => {
    if (typeof window === "undefined") return "";
    const requested = new URLSearchParams(window.location.search).get("open") || "";
    return /^[a-z0-9_-]{1,80}$/.test(requested) ? requested : "";
  }, []);
  const autoOpenNext = useMemo(() => {
    if (typeof window === "undefined") return "";
    const requested = new URLSearchParams(window.location.search).get("next") || "";
    return requested.startsWith("/") && !requested.startsWith("//") ? requested : "";
  }, []);
  const autoOpenStarted = useRef(false);

  const loadSession = useCallback(async () => {
    try {
      // Both endpoints only read the existing central-session cookie, so they
      // can run together instead of adding two network round trips.
      const [data, csrf] = await Promise.all([
        centralRequest("/api/me"),
        centralRequest("/api/csrf"),
      ]);
      setSession(data);
      setCsrfToken(csrf.token || "");
    } catch {
      setSession(null);
      setCsrfToken("");
    } finally {
      setLoading(false);
    }
  }, []);

  useEffect(() => { void loadSession(); }, [loadSession]);

  useEffect(() => {
    if ("serviceWorker" in navigator) {
      void navigator.serviceWorker.register("/sw.js").catch(() => undefined);
    }
    const captureInstallPrompt = (event: Event) => {
      event.preventDefault();
      setInstallPrompt(event as InstallPromptEvent);
      setInstallHint("");
    };
    window.addEventListener("beforeinstallprompt", captureInstallPrompt);
    return () => window.removeEventListener("beforeinstallprompt", captureInstallPrompt);
  }, []);

  const products = useMemo<EcosystemProduct[]>(() => {
    const available = session?.products || [];
    // EVA is the single operational product.  The old ERP record is kept in
    // the access database only for migration/history and must never be used
    // to open the EVA, otherwise it creates an SSO token for the wrong target.
    const eva = available.find((product) => product.id === "disparador_freemobi");
    return (eva ? [eva] : [])
      .filter(hasLaunchUrl)
      .map((product) => ({ ...product, iconName: iconName(product), label: productLabel(product) }));
  }, [session]);

  async function installEVA() {
    if (!installPrompt) {
      const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent);
      setInstallHint(isIOS
        ? "No iPhone ou iPad, toque em Compartilhar e depois em Adicionar Ã  Tela de InÃ­cio."
        : "No Android, abra o menu do navegador e escolha Instalar aplicativo.");
      return;
    }
    await installPrompt.prompt();
    const choice = await installPrompt.userChoice;
    if (choice.outcome === "accepted") setInstallPrompt(null);
  }

  async function login(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const document = cpf.replace(/\D/g, "");
    if (document.length !== 11) return setError("Informe os 11 dÃ­gitos do CPF.");
    setSubmitting(true);
    setError("");
    try {
      const data = await centralRequest("/api/auth/login", { method: "POST", body: JSON.stringify({ identifier: document, cpf: document, password }) });
      setSession(data);
      setPassword("");
      const csrf = await centralRequest("/api/csrf");
      setCsrfToken(csrf.token || "");
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "NÃ£o foi possÃ­vel entrar.");
    } finally {
      setSubmitting(false);
    }
  }

  async function openProduct(productId: string, nextPath = "", fallbackUrl = "") {
    setSubmitting(true);
    setError("");
    setFallbackProductUrl("");
    try {
      let token = csrfToken;
      let data;
      try {
        data = await centralRequest("/api/sso/token", { method: "POST", headers: token ? { "x-csrf-token": token } : {}, body: JSON.stringify({ productId }) });
      } catch (reason) {
        if (!(reason instanceof Error) || !reason.message.includes("HTTP 403")) throw reason;
        const csrf = await centralRequest("/api/csrf");
        token = csrf.token || "";
        data = await centralRequest("/api/sso/token", { method: "POST", headers: token ? { "x-csrf-token": token } : {}, body: JSON.stringify({ productId }) });
      }
      const target = new URL(data.targetUrl, window.location.origin);
      if (nextPath) target.searchParams.set("next", nextPath);
      window.location.assign(target.toString());
    } catch (reason) {
      setError(reason instanceof Error ? reason.message : "NÃ£o foi possÃ­vel abrir o sistema.");
      setFallbackProductUrl(fallbackUrl);
      setSubmitting(false);
    }
  }

  useEffect(() => {
    if (!session || !csrfToken || !autoOpenProduct || autoOpenStarted.current || submitting) return;
    if (!session.products.some((product) => product.id === autoOpenProduct)) {
      setError("Seu usuÃ¡rio nÃ£o possui acesso a este sistema.");
      return;
    }
    autoOpenStarted.current = true;
    const product = session.products.find((item) => item.id === autoOpenProduct);
    void openProduct(autoOpenProduct, autoOpenNext, product?.url || "");
  }, [session, csrfToken, autoOpenProduct, autoOpenNext, submitting]);

  async function logout() {
    await centralRequest("/api/auth/logout", { method: "POST", headers: csrfToken ? { "x-csrf-token": csrfToken } : {} }).catch(() => {});
    setSession(null);
    setCsrfToken("");
    setCpf("");
    setPassword("");
  }

  if (loading) return <main className="ecosystem-shell ecosystem-gate"><section className="ecosystem-hero"><div className="ecosystem-kicker"><Boxes size={18} /> Yatta Tecnologia</div><h1>Preparando seu acesso.</h1></section></main>;

  if (!session) {
    return (
      <main className="ecosystem-shell ecosystem-gate">
        <section className="ecosystem-orbital" aria-hidden="true"><span /><span /><span /></section>
        <section className="ecosystem-hero">
          <div className="ecosystem-kicker"><Boxes size={18} /> Ecossistema Yatta</div>
          <h1>Um Ãºnico login para os seus sistemas.</h1>
          <p>Use seu CPF e senha. ApÃ³s entrar, vocÃª verÃ¡ somente os produtos autorizados para o seu perfil e empresa.</p>
          <div className="ecosystem-update-note"><ShieldCheck size={18} /><span>EVA, ClÃ­nica, Academy, Cofre, Fruto Proibido e demais acessos sÃ£o liberados por permissÃ£o central.</span></div>
        </section>
        <section className="ecosystem-panel ecosystem-pin-panel" aria-label="Login Yatta">
          <div className="ecosystem-install">
            <button className="ecosystem-primary" type="button" onClick={() => void installEVA()}>
              <Download size={18} /> Baixar aplicativo EVA
            </button>
            <p>Instale no celular para abrir a EVA diretamente pelo Ã­cone.</p>
            {installHint ? <p className="ecosystem-install-hint" role="status">{installHint}</p> : null}
          </div>
          <div className="ecosystem-panel-head"><div><span>Acesso seguro</span><h2>Entrar na Yatta</h2></div><strong>CPF</strong></div>
          <form className="ecosystem-pin-form" onSubmit={login}>
            <label>CPF<input value={cpf} onChange={(event) => { setCpf(normalizeCpf(event.target.value)); setError(""); }} inputMode="numeric" autoComplete="username" placeholder="000.000.000-00" /></label>
            <label>Senha<input value={password} onChange={(event) => setPassword(event.target.value)} type="password" autoComplete="current-password" placeholder="Sua senha" /></label>
            {error ? <p className="ecosystem-pin-error" role="alert">{error}</p> : null}
            <button className="ecosystem-primary" type="submit" disabled={submitting}>{submitting ? "Entrando..." : <><KeyRound size={18} /> Entrar</>}</button>
          </form>
          <a className="ecosystem-secondary" href="/gestor-usuarios/">Recuperar acesso ou abrir GestÃ£o Central</a>
        </section>
      </main>
    );
  }

  const clinicEnabled = products.some((product) => product.id === "gestor_clinica");
  return (
    <main className="ecosystem-shell">
      <section className="ecosystem-orbital" aria-hidden="true"><span /><span /><span /></section>
      <section className="ecosystem-hero">
        <div className="ecosystem-kicker"><Boxes size={18} /> Yatta Tecnologia</div>
        <h1>OlÃ¡, {session.user?.name || "usuÃ¡rio"}.</h1>
        <p>Escolha um sistema. Cada abertura usa uma autorizaÃ§Ã£o temporÃ¡ria e respeita a sua empresa, funÃ§Ã£o e permissÃµes.</p>
        <div className="ecosystem-actions">
          <a className="ecosystem-secondary" href="/gestor-usuarios/">UsuÃ¡rios e permissÃµes</a>
          <button className="ecosystem-secondary" type="button" onClick={() => void logout()}><LogOut size={18} /> Sair</button>
        </div>
      </section>
      <section className="ecosystem-panel">
        <div className="ecosystem-panel-head"><div><span>Seus acessos</span><h2>Sistemas disponÃ­veis</h2></div><strong>{products.length} liberado(s)</strong></div>
        {error ? <div className="ecosystem-pin-error" role="alert"><p>{error}</p>{fallbackProductUrl ? <a className="ecosystem-secondary" href={fallbackProductUrl}>Abrir sistema diretamente</a> : null}</div> : null}
        <div className="ecosystem-grid ecosystem-grid-compact">
          {products.map((product) => (
            <button className="ecosystem-card ecosystem-card-compact" type="button" key={product.id} onClick={() => void openProduct(product.id, "", product.url)} disabled={submitting}>
              <span className="ecosystem-icon"><ProductIcon icon={product.iconName} /></span>
              <span><strong>{product.label}</strong></span><em>Abrir</em>
            </button>
          ))}
          {!products.length ? <p className="ecosystem-pin-error">Este usuÃ¡rio ainda nÃ£o possui sistemas liberados. Solicite acesso ao administrador.</p> : null}
        </div>
        <div className="ecosystem-access-status" aria-label="Status de produtos">
          <span><ShieldCheck size={15} /> MobiMedical {clinicEnabled ? "liberado pela ClÃ­nica" : "sob permissÃ£o"}</span>
          <span><ShieldCheck size={15} /> CatÃ¡logo sincronizado com suas permissÃµes</span>
        </div>
      </section>
    </main>
  );
}

