import { checkRateLimit, getClientIp, rateLimitResponse } from "@/lib/security/rate-limit";
import { listApprovedActiveSellersForEva } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";

type ParsedIpList = string[] | null;

function parseAllowedIps(): ParsedIpList {
  const raw = process.env.EVA_ALLOWED_IPS;
  if (!raw) return null;
  const list = raw
    .split(",")
    .map((item) => item.trim())
    .filter(Boolean);
  return list.length ? list : null;
}

function isIpAllowed(ip: string, allowed: ParsedIpList) {
  if (!allowed || allowed.length === 0) return true;
  return allowed.includes(ip);
}

export async function GET(request: Request) {
  const expectedToken = process.env.EVA_API_TOKEN;
  const providedToken = request.headers.get("x-eva-api-key");
  if (!expectedToken || providedToken !== expectedToken) {
    return Response.json({ error: "Token de integracao invalido ou ausente." }, { status: 401 });
  }

  const ip = getClientIp(request);
  const allowedIps = parseAllowedIps();
  if (!isIpAllowed(ip, allowedIps)) {
    return Response.json({ error: "IP nao autorizado para integracao EVA." }, { status: 403 });
  }

  const rate = await checkRateLimit(`eva-approved-sellers:${ip}`, 60, 60 * 1000);
  if (!rate.allowed) return rateLimitResponse(rate.resetAt);

  const sellers = await listApprovedActiveSellersForEva();
  return Response.json({
    sellers: sellers.map((seller) => ({
      id: seller.id,
      name: seller.name,
      email: seller.email,
      scoreTotal: seller.scoreTotal,
      currentLevel: seller.currentLevel,
      dailyLeadLimit: seller.dailyLeadLimit,
      approvedAt: seller.approvedAt ?? null,
    })),
  });
}
