import { useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { AlertTriangle, Undo2, Unlock } from "lucide-react";
import { Badge, Button, Card, EmptyState, Field } from "../../ui";
import { DataTable } from "../../DataTable";
import { QueryError, QueryLoading } from "../../QueryState";
import { formatDateBr } from "../celomar/parsers";
import { resolveOrganizationId } from "../../../lib/payment-settings";
import {
  listLutoImportBatches,
  releaseLutoImportBilling,
  rollbackLutoImport,
  type LutoImportBatch,
  type LutoImportJobStatus,
} from "./api";

const statusText: Record<
  LutoImportJobStatus,
  { label: string; tone: "neutral" | "success" | "warning" | "info" }
> = {
  STAGED: { label: "Preparado", tone: "info" },
  APPROVED: { label: "Aprovado", tone: "info" },
  COMMITTED: { label: "Gravado", tone: "success" },
  ROLLED_BACK: { label: "Desfeito", tone: "neutral" },
  EXPIRED: { label: "Expirado (prepare de novo)", tone: "warning" },
};

function shortDate(iso: string | null): string {
  return iso && /^\d{4}-\d{2}-\d{2}/.test(iso) ? formatDateBr(iso.slice(0, 10)) : "—";
}

type Pending =
  | { kind: "release"; batch: LutoImportBatch }
  | { kind: "rollback"; batch: LutoImportBatch; step: 1 | 2 };

/**
 * Lotes da carteira importada (painel da Luto em Importações). Depois da
 * gravação, o administrador libera a cobrança das mensalidades em aberto ou
 * desfaz o lote (com confirmação dupla). As duas ações vão pela Edge Function
 * luto-import; o banco confere admin.full e as regras do lote.
 */
export function LutoImportBatches({
  tenantSlug,
  canManage,
}: {
  tenantSlug: string;
  canManage: boolean;
}) {
  const queryClient = useQueryClient();
  const queryKey = ["luto-import-batches", tenantSlug];
  const query = useQuery({
    queryKey,
    queryFn: async () => listLutoImportBatches(await resolveOrganizationId(tenantSlug)),
  });
  const [pending, setPending] = useState<Pending | null>(null);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");
  const [failure, setFailure] = useState("");

  function start(next: Pending) {
    setPending(next);
    setReason("");
    setFailure("");
    setNotice("");
  }

  async function run(action: () => Promise<string>) {
    setBusy(true);
    setFailure("");
    try {
      const message = await action();
      setPending(null);
      setNotice(message);
      await queryClient.invalidateQueries({ queryKey });
    } catch (error) {
      setFailure(error instanceof Error ? error.message : "Não foi possível concluir.");
    } finally {
      setBusy(false);
    }
  }

  const release = (batch: LutoImportBatch) =>
    run(async () => {
      const result = await releaseLutoImportBilling({
        tenantSlug,
        importJobId: batch.importJobId,
        openInstallments: true,
        futureBilling: false,
      });
      const released = Number(result.openInstallmentsReleased ?? 0);
      return `Cobrança liberada: ${released} mensalidade(s) em aberto podem ser cobradas.`;
    });

  const rollback = (batch: LutoImportBatch) =>
    run(async () => {
      await rollbackLutoImport({
        tenantSlug,
        importJobId: batch.importJobId,
        reason: reason.trim(),
      });
      return "Lote desfeito. Nada foi apagado: contratos e famílias ficaram cancelados.";
    });

  const batches = query.data ?? [];
  const reasonOk = reason.trim().length >= 5 && reason.trim().length <= 500;

  return (
    <Card
      title="Lotes importados da carteira"
      description="Lotes da carteira do plano já preparados ou gravados. Depois de gravar, libere a cobrança ou desfaça o lote."
    >
      {notice && (
        <p className="form-status" role="status">
          {notice}
        </p>
      )}
      {query.isLoading && <QueryLoading label="Carregando lotes…" />}
      {query.error && <QueryError error={query.error} />}
      {!query.isLoading && !query.error && batches.length === 0 && (
        <EmptyState
          title="Nenhum lote importado"
          description="Os lotes aparecem aqui depois que a carteira é preparada para gravação."
        />
      )}
      {!query.isLoading && !query.error && batches.length > 0 && (
        <DataTable
          rows={batches}
          getKey={(row) => row.importJobId}
          columns={[
            { key: "created", header: "Preparado em", render: (row) => shortDate(row.createdAt) },
            {
              key: "status",
              header: "Situação",
              render: (row) => (
                <Badge tone={statusText[row.status].tone}>{statusText[row.status].label}</Badge>
              ),
            },
            { key: "families", header: "Famílias", render: (row) => row.families },
            { key: "contracts", header: "Contratos", render: (row) => row.contracts },
            {
              key: "released",
              header: "Cobrança liberada",
              render: (row) =>
                row.status === "COMMITTED"
                  ? `${row.summary.openInstallmentsReleased ?? 0} de ${row.summary.openInstallments ?? 0} em aberto`
                  : row.status === "ROLLED_BACK"
                    ? `Desfeito em ${shortDate(row.rolledBackAt)}`
                    : "—",
            },
            {
              key: "actions",
              header: "",
              render: (row) =>
                canManage && row.status === "COMMITTED" ? (
                  <div className="card-actions">
                    <Button
                      variant="secondary"
                      disabled={busy}
                      onClick={() => start({ kind: "release", batch: row })}
                    >
                      <Unlock size={15} /> Liberar cobrança das mensalidades em aberto
                    </Button>
                    <Button
                      variant="secondary"
                      disabled={busy}
                      onClick={() => start({ kind: "rollback", batch: row, step: 1 })}
                    >
                      <Undo2 size={15} /> Desfazer lote
                    </Button>
                  </div>
                ) : null,
            },
          ]}
        />
      )}
      {!canManage && batches.some((row) => row.status === "COMMITTED") && (
        <p className="muted">Só o administrador libera a cobrança ou desfaz um lote.</p>
      )}

      {pending?.kind === "release" && (
        <section className="notice" aria-label="Confirmar liberação da cobrança">
          <AlertTriangle size={19} aria-hidden="true" />
          <div>
            <strong>Liberar a cobrança das mensalidades em aberto?</strong>
            <p>
              As mensalidades em aberto deste lote ({pending.batch.families} famílias) passam a
              poder ser cobradas pelo sistema. As que já foram pagas nunca são cobradas.
            </p>
            {failure && (
              <p className="field-error" role="alert">
                {failure}
              </p>
            )}
            <div className="card-actions">
              <Button variant="secondary" disabled={busy} onClick={() => setPending(null)}>
                Voltar
              </Button>
              <Button disabled={busy} onClick={() => void release(pending.batch)}>
                {busy ? "Liberando…" : "Confirmar liberação"}
              </Button>
            </div>
          </div>
        </section>
      )}

      {pending?.kind === "rollback" && pending.step === 1 && (
        <section className="notice" aria-label="Desfazer lote: motivo">
          <AlertTriangle size={19} aria-hidden="true" />
          <div>
            <strong>Desfazer o lote gravado em {shortDate(pending.batch.committedAt)}?</strong>
            <p>
              Contratos, assinaturas e mensalidades do lote ficam cancelados e as famílias inativas.
              Nada é apagado. Se já houver cobrança emitida, pagamento ou atendimento ligado ao
              lote, o sistema recusa.
            </p>
            <Field label="Motivo (obrigatório)" hint="De 5 a 500 letras.">
              <input
                maxLength={500}
                value={reason}
                onChange={(event) => setReason(event.target.value)}
              />
            </Field>
            <div className="card-actions">
              <Button variant="secondary" onClick={() => setPending(null)}>
                Voltar
              </Button>
              <Button disabled={!reasonOk} onClick={() => setPending({ ...pending, step: 2 })}>
                Continuar
              </Button>
            </div>
          </div>
        </section>
      )}

      {pending?.kind === "rollback" && pending.step === 2 && (
        <section className="notice" aria-label="Desfazer lote: confirmação final">
          <AlertTriangle size={19} aria-hidden="true" />
          <div>
            <strong>Tem certeza? Esta é a confirmação final.</strong>
            <p>
              {pending.batch.families} famílias e {pending.batch.contracts} contratos deste lote
              serão desfeitos. Motivo: {reason.trim()}
            </p>
            {failure && (
              <p className="field-error" role="alert">
                {failure}
              </p>
            )}
            <div className="card-actions">
              <Button variant="secondary" disabled={busy} onClick={() => setPending(null)}>
                Não desfazer
              </Button>
              <Button disabled={busy} onClick={() => void rollback(pending.batch)}>
                {busy ? "Desfazendo…" : "Sim, desfazer o lote"}
              </Button>
            </div>
          </div>
        </section>
      )}
    </Card>
  );
}
