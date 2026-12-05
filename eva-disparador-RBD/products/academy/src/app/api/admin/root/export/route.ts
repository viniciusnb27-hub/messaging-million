import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";
import { getAcademyBootstrap } from "@/lib/repositories/academy-repository";

export const runtime = "nodejs";

function csvCell(value: unknown) {
  const text = String(value ?? "");
  return `"${text.replaceAll('"', '""')}"`;
}

function matchesRootFilter(
  seller: Awaited<ReturnType<typeof getAcademyBootstrap>>["sellers"][number],
  filter: string,
  term: string
) {
  const matchesTerm =
    !term ||
    [seller.name, seller.email, seller.centralUserId ?? ""].some((value) => value.toLowerCase().includes(term));
  const matchesFilter =
    filter === "all" ||
    (filter === "risk" && (seller.complianceStatus !== "safe" || seller.scoreTotal < 70)) ||
    (filter === "certified" && Boolean(seller.certifiedAt)) ||
    (filter === "blocked" && Boolean(seller.blockedUntil)) ||
    (filter === "approved" && Boolean(seller.approved)) ||
    (filter === "eva-pending" && !seller.approved && seller.scoreTotal >= 70 && seller.complianceStatus === "safe") ||
    (filter === "level3plus" && seller.currentLevel >= 3);

  return matchesTerm && matchesFilter;
}

export async function GET(request: Request) {
  const session = await requireAcademyRootAdmin();
  const data = await getAcademyBootstrap(session);
  const url = new URL(request.url);
  const filter = url.searchParams.get("filter") ?? "all";
  const term = (url.searchParams.get("q") ?? "").trim().toLowerCase();
  const sellers = data.sellers.filter((seller) => matchesRootFilter(seller, filter, term));
  const rows = [
    [
      "nome",
      "email",
      "role",
      "score_total",
      "nivel",
      "compliance",
      "limite_diario",
      "leads_hoje",
      "simulacoes_aprovadas",
      "crm_percentual",
      "conversao",
      "resposta",
      "aprovado",
      "certificado_em",
      "bloqueado_ate",
    ],
    ...sellers.map((seller) => [
      seller.name,
      seller.email,
      seller.role,
      seller.scoreTotal,
      seller.currentLevel,
      seller.complianceStatus,
      seller.dailyLeadLimit,
      seller.leadsAssignedToday,
      seller.simulationsPassed,
      seller.crmCompletionRate,
      seller.conversionRate,
      seller.responseRate,
      seller.approved ? "sim" : "nao",
      seller.certifiedAt ?? "",
      seller.blockedUntil ?? "",
    ]),
  ];

  const csv = rows.map((row) => row.map(csvCell).join(",")).join("\n");
  return new Response(csv, {
    headers: {
      "content-type": "text/csv; charset=utf-8",
      "content-disposition": `attachment; filename="yatta-academy-alunos.csv"`,
    },
  });
}
