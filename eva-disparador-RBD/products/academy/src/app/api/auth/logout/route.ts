import { NextResponse } from "next/server";
import { academySessionCookie } from "@/lib/auth/central-types";
import { validateRequestOrigin } from "@/lib/security/request-guard";

export const dynamic = "force-dynamic";

export async function POST(request: Request) {
  const originError = validateRequestOrigin(request);
  if (originError) return originError;

  const response = NextResponse.json({ ok: true });
  response.cookies.set(academySessionCookie, "", {
    httpOnly: true,
    sameSite: "lax",
    secure: process.env.NODE_ENV === "production",
    path: "/",
    maxAge: 0,
  });
  return response;
}
