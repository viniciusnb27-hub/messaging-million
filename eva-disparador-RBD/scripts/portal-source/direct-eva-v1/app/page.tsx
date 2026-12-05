"use client";

import { useEffect, useMemo } from "react";

const EVA_LOGIN_URL = "https://crm.yattatecnologia.com/login";
const EVA_ORIGIN = "https://crm.yattatecnologia.com";

function safeNextPath(search: string) {
  const requested = new URLSearchParams(search).get("next") || "";
  if (!requested.startsWith("/")) return "";

  const resolved = new URL(requested, EVA_ORIGIN);
  return resolved.origin === EVA_ORIGIN
    ? `${resolved.pathname}${resolved.search}${resolved.hash}`
    : "";
}

/**
 * The public Yatta home is the EVA entrypoint only. It must not establish a
 * Central/Portal session or mint an SSO token before the user reaches EVA.
 * Other Portal products retain their own explicit URLs and services.
 */
export default function DirectEvaEntry() {
  const target = useMemo(() => {
    const url = new URL(EVA_LOGIN_URL);
    const next = typeof window === "undefined" ? "" : safeNextPath(window.location.search);
    if (next) url.searchParams.set("next", next);
    return url.toString();
  }, []);

  useEffect(() => {
    window.location.replace(target);
  }, [target]);

  return (
    <main>
      <p>
        Abrindo o acesso seguro da EVA. Se o redirecionamento nao iniciar,
        <a href={target}> continue para a EVA</a>.
      </p>
    </main>
  );
}

export { safeNextPath };
