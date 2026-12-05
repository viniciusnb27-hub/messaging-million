import { NextRequest, NextResponse } from "next/server";
import { academySessionCookie } from "@/lib/auth/central-types";
import { academyPublicUrl } from "@/lib/auth/public-url";

// Login unico pela EVA: sem cookie de sessao vai para /login ("Entre pela EVA").
// Nao ha seletor de empresa. Os redirects usam a URL publica, nunca request.url
// (atras do proxy ele vira 0.0.0.0).
export function middleware(request: NextRequest) {
  if (!request.nextUrl.pathname.startsWith("/app")) return NextResponse.next();

  const hasSession = Boolean(request.cookies.get(academySessionCookie)?.value);
  if (!hasSession) {
    const loginUrl = academyPublicUrl("/login");
    loginUrl.searchParams.set("next", request.nextUrl.pathname);
    return NextResponse.redirect(loginUrl);
  }

  return NextResponse.next();
}

export const config = {
  matcher: ["/app/:path*"],
};
