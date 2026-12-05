import { NextResponse } from "next/server";
import { loginWithEvaSso } from "@/lib/auth/central-auth";
import { SESSION_TTL_SECONDS, SsoError } from "@/lib/auth/eva-sso";
import { academyPublicUrl } from "@/lib/auth/public-url";
import { academySessionCookie } from "@/lib/auth/central-types";

export const dynamic = "force-dynamic";
export const runtime = "nodejs";

// eva_ensure_profile recusa com 42501 (inativo, sem empresa ativa ou so-cliente).
function isNoAccessError(error: unknown) {
  return typeof error === "object" && error !== null && (error as { code?: unknown }).code === "42501";
}

// A EVA faz POST do assertion no corpo (form), nunca na URL.
export async function POST(request: Request) {
  // CSRF de login: so a origem da EVA (ou requisicao sem Origin) pode postar o assertion.
  const origin = request.headers.get("origin");
  const allowedOrigin = (process.env.EVA_APP_ORIGIN?.trim() || "https://crm.yattatecnologia.com").replace(/\/$/, "");
  if (origin !== null && origin.replace(/\/$/, "") !== allowedOrigin) {
    return NextResponse.json({ error: "Origem nao permitida." }, { status: 403 });
  }

  const form = await request.formData().catch(() => null);
  const assertion = form?.get("assertion");
  if (typeof assertion !== "string" || !assertion.trim()) {
    return NextResponse.json({ error: "Assertion obrigatoria." }, { status: 400 });
  }

  try {
    const { token } = await loginWithEvaSso(assertion.trim());
    const response = NextResponse.redirect(academyPublicUrl("/app"), { status: 303 });
    response.headers.set("Cache-Control", "no-store");
    response.cookies.set(academySessionCookie, token, {
      httpOnly: true,
      sameSite: "lax",
      secure: process.env.NODE_ENV === "production",
      path: "/",
      maxAge: SESSION_TTL_SECONDS,
    });
    return response;
  } catch (error) {
    // Detalhe so para erros de assertion; o resto vira mensagem generica.
    if (isNoAccessError(error)) {
      return NextResponse.json({ error: "Seu usuario nao tem acesso ao Academy. Fale com um administrador." }, { status: 403 });
    }
    const message = error instanceof SsoError ? error.message : "SSO EVA indisponivel.";
    return NextResponse.json({ error: message }, { status: error instanceof SsoError ? 401 : 503 });
  }
}

export async function GET() {
  const response = NextResponse.redirect(academyPublicUrl("/login?sso=legacy_get_disabled"), { status: 302 });
  response.headers.set("Cache-Control", "no-store");
  return response;
}
