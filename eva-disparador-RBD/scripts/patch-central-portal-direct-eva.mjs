import { readFileSync, writeFileSync } from "node:fs";
import { resolve } from "node:path";

const target = resolve(process.argv[2] || "");
if (!process.argv[2]) {
  throw new Error("Usage: node patch-central-portal-direct-eva.mjs <app/page.tsx>");
}

let source = readFileSync(target, "utf8");

function replaceOnce(label, before, after) {
  const first = source.indexOf(before);
  if (first < 0) return false;
  if (source.indexOf(before, first + before.length) >= 0) {
    throw new Error(`Ambiguous source contract: ${label}`);
  }
  source = source.replace(before, after);
  return true;
}

replaceOnce(
  "central role helper",
  'const centralUrl = "/gestor-usuarios";\n',
  'const centralUrl = "/gestor-usuarios";\n\nfunction canBrowseCatalog(role?: string) {\n  return ["master", "c_level"].includes(String(role || "").toLowerCase());\n}\n',
);

replaceOnce(
  "navigation mode",
  `  const autoOpenNext = useMemo(() => {
    if (typeof window === "undefined") return "";
    const requested = new URLSearchParams(window.location.search).get("next") || "";
    return requested.startsWith("/") && !requested.startsWith("//") ? requested : "";
  }, []);
  const autoOpenStarted = useRef(false);
`,
  `  const autoOpenNext = useMemo(() => {
    if (typeof window === "undefined") return "";
    const requested = new URLSearchParams(window.location.search).get("next") || "";
    return requested.startsWith("/") && !requested.startsWith("//") ? requested : "";
  }, []);
  const navigationMode = useMemo(() => {
    if (typeof window === "undefined") return { catalogRequested: false, suspendAutoOpen: false };
    const params = new URLSearchParams(window.location.search);
    return {
      catalogRequested: params.get("catalog") === "1",
      suspendAutoOpen: params.get("sso_error") === "1" || params.get("auto") === "0",
    };
  }, []);
  const autoOpenStarted = useRef(false);
`,
);

replaceOnce(
  "direct EVA routing",
  `  useEffect(() => {
    if (!session || !csrfToken || !autoOpenProduct || autoOpenStarted.current || submitting) return;
    if (!session.products.some((product) => product.id === autoOpenProduct)) {
      setError("Seu usuário não possui acesso a este sistema.");
      return;
    }
    autoOpenStarted.current = true;
    const product = session.products.find((item) => item.id === autoOpenProduct);
    void openProduct(autoOpenProduct, autoOpenNext, product?.url || "");
  }, [session, csrfToken, autoOpenProduct, autoOpenNext, submitting]);
`,
  `  useEffect(() => {
    if (!session || !csrfToken || autoOpenStarted.current || submitting) return;

    const showCatalog = navigationMode.catalogRequested && canBrowseCatalog(session.user?.role);
    if (navigationMode.suspendAutoOpen || (showCatalog && !autoOpenProduct)) return;

    const targetProductId = autoOpenProduct || "disparador_freemobi";
    const product = session.products.find((item) => item.id === targetProductId);
    if (!product) {
      setError(
        autoOpenProduct
          ? "Seu usuário não possui acesso a este sistema."
          : "Seu usuário ainda não possui acesso à EVA.",
      );
      return;
    }

    autoOpenStarted.current = true;
    void openProduct(targetProductId, autoOpenNext, product.url || "");
  }, [session, csrfToken, autoOpenProduct, autoOpenNext, navigationMode, submitting]);
`,
);

replaceOnce(
  "portal error status",
  `  const data = await response.json().catch(() => ({}));
  if (!response.ok) throw new Error(data.error || "Não foi possível concluir o acesso.");
`,
  `  const body = await response.text();
  const data = (() => {
    try { return JSON.parse(body); } catch { return {}; }
  })();
  if (!response.ok) {
    const detail = typeof data.error === "string" ? data.error : "Não foi possível concluir o acesso.";
    throw new Error(detail + " (HTTP " + response.status + ")");
  }
`,
);

writeFileSync(target, source, "utf8");
console.log("Applied central portal direct-EVA forward-fix.");
