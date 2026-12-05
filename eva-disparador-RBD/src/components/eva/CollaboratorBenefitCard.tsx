import { useCallback, useEffect, useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { evaRpc, type EvaRpcResult } from "@/integrations/supabase/rpc";

// "Cortesia — equipe interna" (20261019210000): every collaborator and seller gets a
// MobiMedical patient account paid by EVA. The database authorizes the
// C-Level, records every change and keeps the person PAGANTE in LSX only while
// they are an active collaborator. Since 20261117400100 only the EVA singleton
// owner grants (eligibility stays global) and the mobile must already be on the
// collaborator's own account: a typed number no longer stands in for it.

export type CollaboratorBenefitRow = {
  userId: string;
  name: string;
  role: string;
  eligible: boolean;
  status: "NOT_GRANTED" | "PAGANTE" | "CANCELADO" | "ATRASADO" | "OWN_PLAN" | string;
  benefitId: string | null;
  patientAccessActive: boolean;
  blockers: string[];
};

function unwrap({ data, error }: EvaRpcResult<unknown>): unknown {
  if (error) throw new Error(error.message || "rpc_failed");
  return data;
}

const OWNER_REQUIRED_TEXT = "Só o dono da EVA concede a cortesia.";

const COLLABORATOR_ERROR_TEXT: Record<string, string> = {
  collaborator_benefit_owner_required: OWNER_REQUIRED_TEXT,
};

const COLLABORATOR_BLOCKER_TEXT: Record<string, string> = {
  NOT_ELIGIBLE: "Não está ativo na equipe",
  CPF_MISSING: "Falta o CPF no cadastro da equipe",
  PHONE_MISSING: "Falta o celular na conta do colaborador (ele cadastra no próprio acesso)",
  PHONE_DIFFERS: "O celular informado é diferente do cadastro",
  PHONE_IN_USE: "O celular já está em outro cadastro",
  LEAD_MISSING: "Cadastre o colaborador como lead no CRM com esse celular",
  LEAD_AMBIGUOUS: "Há mais de um lead com esse celular",
  LEAD_LINKED_TO_ANOTHER_ACCOUNT: "O lead desse celular já pertence a outra conta",
  LEAD_LINK_INACTIVE: "O vínculo com o lead está inativo",
  LEAD_ALREADY_COVERED: "Esse lead já tem a cortesia",
  NOT_A_COLLABORATOR: "Não é colaborador",
};

const STATUS_TEXT: Record<
  string,
  { label: string; tone: "success" | "warning" | "neutral" | "danger" }
> = {
  NOT_GRANTED: { label: "Sem cortesia", tone: "neutral" },
  PAGANTE: { label: "Ativo", tone: "success" },
  CANCELADO: { label: "Inativo", tone: "danger" },
  ATRASADO: { label: "Pendente", tone: "warning" },
  OWN_PLAN: { label: "Plano próprio", tone: "neutral" },
};

function parseRows(value: unknown): CollaboratorBenefitRow[] {
  if (!value || typeof value !== "object") throw new Error("overview_unavailable");
  const list = (value as Record<string, unknown>).collaborators;
  if (!Array.isArray(list)) throw new Error("overview_unavailable");
  return list.map((item) => {
    const row = item as Record<string, unknown>;
    return {
      userId: String(row.userId),
      name: typeof row.name === "string" ? row.name : "Colaborador",
      role: typeof row.role === "string" ? row.role : "",
      eligible: row.eligible === true,
      status: typeof row.status === "string" ? row.status : "NOT_GRANTED",
      benefitId: typeof row.benefitId === "string" ? row.benefitId : null,
      patientAccessActive: row.patientAccessActive === true,
      blockers: Array.isArray(row.blockers) ? row.blockers.map(String) : [],
    };
  });
}

export function CollaboratorBenefitCard({
  empresaId,
  canGrant = true,
}: {
  empresaId: string;
  /** Server-confirmed EVA owner (runtime ownerCLevel). Everyone else does not see the grant buttons. */
  canGrant?: boolean;
}) {
  const [rows, setRows] = useState<CollaboratorBenefitRow[] | null>(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");

  const load = useCallback(async () => {
    setError("");
    try {
      setRows(
        parseRows(
          unwrap(await evaRpc("eva_collaborator_benefit_overview", { p_empresa: empresaId })),
        ),
      );
    } catch {
      setRows(null);
      setError(
        "Não foi possível carregar a cortesia. Ela é gerenciada pela diretoria no EVA Flow, na empresa MobiMedical.",
      );
    }
  }, [empresaId]);

  useEffect(() => {
    if (empresaId) void load();
  }, [empresaId, load]);

  async function run(action: () => Promise<unknown>, done: string) {
    if (busy) return;
    setBusy(true);
    setNotice("");
    setError("");
    try {
      const result = (await action()) as Record<string, unknown> | null;
      if (result?.status === "BLOCKED" && Array.isArray(result.blockers)) {
        setError(
          result.blockers
            .map((code) => COLLABORATOR_BLOCKER_TEXT[String(code)] ?? String(code))
            .join("; "),
        );
      } else {
        setNotice(done);
      }
      await load();
    } catch (failure) {
      const code = failure instanceof Error ? failure.message : "";
      setError(COLLABORATOR_ERROR_TEXT[code] ?? "Não foi possível concluir. Tente novamente.");
    } finally {
      setBusy(false);
    }
  }

  if (!empresaId) return null;
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="flex flex-wrap items-start justify-between gap-3 border-b border-border/70 px-6 py-5">
        <div>
          <h2 className="text-lg font-semibold">Cortesia — equipe interna</h2>
          <p className="mt-1 text-sm text-muted-foreground">
            Telemedicina MobiMedical paga pela Eva para todos os colaboradores e vendedores,
            inclusive das franquias (CLT e MEI). Só o titular, sem dependentes. Fica ativa enquanto
            a pessoa estiver ativa na equipe. Sem cobrança, sem comissão e fora da receita.
          </p>
        </div>
        {canGrant ? (
          <Button
            type="button"
            disabled={busy || !rows}
            onClick={() =>
              void run(
                async () =>
                  unwrap(
                    await evaRpc("eva_collaborator_benefit_grant_all", {
                      p_empresa: empresaId,
                      p_reason: "Cortesia — equipe interna concedida à equipe",
                    }),
                  ),
                "Cortesia concedida a quem estava pronto. Veja abaixo o que falta para os demais.",
              )
            }
          >
            Conceder a todos
          </Button>
        ) : (
          <p className="text-sm text-muted-foreground">{OWNER_REQUIRED_TEXT}</p>
        )}
      </div>
      {error ? (
        <p role="alert" className="px-6 pt-4 text-sm text-destructive">
          {error}
        </p>
      ) : null}
      {notice ? (
        <p role="status" className="px-6 pt-4 text-sm text-muted-foreground">
          {notice}
        </p>
      ) : null}
      <div className="divide-y divide-border/60">
        {(rows ?? []).map((row) => {
          const status = STATUS_TEXT[row.status] ?? { label: row.status, tone: "neutral" as const };
          const needsPhone = row.blockers.includes("PHONE_MISSING");
          return (
            <div
              key={row.userId}
              className="grid gap-3 px-6 py-4 lg:grid-cols-[minmax(0,1fr)_auto] lg:items-center"
            >
              <div className="min-w-0 space-y-1">
                <div className="flex flex-wrap items-center gap-2">
                  <p className="truncate font-medium">{row.name}</p>
                  <StatusBadge tone={status.tone}>{status.label}</StatusBadge>
                  {row.benefitId && !row.patientAccessActive ? (
                    <span className="text-xs text-muted-foreground">
                      Falta ativar o acesso no portal (Clínica → Conta de paciente)
                    </span>
                  ) : null}
                </div>
                {row.status === "NOT_GRANTED" && row.blockers.length ? (
                  <p className="text-xs text-muted-foreground">
                    {row.blockers.map((code) => COLLABORATOR_BLOCKER_TEXT[code] ?? code).join("; ")}
                  </p>
                ) : null}
              </div>
              <div className="flex flex-wrap items-center gap-2">
                {row.benefitId ? (
                  <Button
                    type="button"
                    variant="outline"
                    disabled={busy}
                    onClick={() =>
                      void run(
                        async () =>
                          unwrap(
                            await evaRpc("eva_collaborator_benefit_revoke", {
                              p_empresa: empresaId,
                              p_benefit_id: row.benefitId,
                              p_reason: "Cortesia — equipe interna revogada pelo C-Level",
                            }),
                          ),
                        `Cortesia de ${row.name} revogada.`,
                      )
                    }
                  >
                    Revogar
                  </Button>
                ) : canGrant ? (
                  <Button
                    type="button"
                    disabled={busy || needsPhone}
                    onClick={() =>
                      void run(
                        async () =>
                          unwrap(
                            await evaRpc("eva_collaborator_benefit_grant", {
                              p_empresa: empresaId,
                              p_user_id: row.userId,
                              p_reason: "Cortesia — equipe interna concedida pelo C-Level",
                            }),
                          ),
                        `Cortesia de ${row.name} concedida.`,
                      )
                    }
                  >
                    Conceder
                  </Button>
                ) : null}
              </div>
            </div>
          );
        })}
      </div>
    </GlassCard>
  );
}
