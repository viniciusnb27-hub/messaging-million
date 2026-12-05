import { useCallback, useEffect, useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { ClinicCourtesyToggle } from "@/components/eva/ClinicCourtesyToggle";
import {
  type ClinicCourtesyAction,
  type ClinicCourtesyDetail,
  clinicCourtesyErrorText,
  courtesyDay,
  courtesyIsOn,
  courtesyLastDay,
  courtesyStatusText,
  fetchClinicCourtesyDetail,
  lsxStatusText,
  runClinicCourtesyAction,
} from "@/lib/eva/clinic-courtesy";

// Cortesia MobiMedical on the client card (Diretoria only, 20261026200100): the
// courtesy is a plan the Diretoria turns on and off here, with immediate effect in
// the portal and in LSX. The database refuses anyone else; for them this card
// renders nothing.

const STATUS_TEXT = {
  ATIVA: { label: "Cortesia ativa", tone: "info" },
  ENCERRADA: { label: "Cortesia encerrada", tone: "neutral" },
  CONVERTIDA: { label: "Convertida em cobrança", tone: "neutral" },
  CANCELADA: { label: "Cortesia cancelada", tone: "danger" },
} as const;

const ACTION_TEXT: Record<string, string> = {
  GRANT: "Ativada",
  EXTEND: "Estendida",
  CLOSE: "Desativada",
  CONVERT: "Convertida em cobrança",
  MARK_TEST: "Marcada como teste",
  UNMARK_TEST: "Deixou de ser teste",
  PAID_EXTERNALLY: "Marcada como paga por fora",
  PAID_EXTERNALLY_OFF: "Deixou de ser paga por fora",
};

export function ClinicCourtesyCard({
  empresaId,
  clientId,
}: {
  empresaId: string;
  clientId: string;
}) {
  const [detail, setDetail] = useState<ClinicCourtesyDetail | null>(null);
  const [reason, setReason] = useState("");
  const [days, setDays] = useState("15");
  const [busy, setBusy] = useState(false);
  const [notice, setNotice] = useState("");
  const [error, setError] = useState("");

  const load = useCallback(async () => {
    try {
      setDetail(await fetchClinicCourtesyDetail(empresaId, clientId));
    } catch {
      setDetail(null);
    }
  }, [empresaId, clientId]);

  useEffect(() => {
    if (empresaId && clientId) void load();
  }, [empresaId, clientId, load]);

  if (!detail) return null;
  const courtesy = detail.courtesy;
  const on = courtesyIsOn(courtesy);
  const lsx = lsxStatusText(detail.lsx);
  const toggle = (
    <ClinicCourtesyToggle
      empresaId={empresaId}
      clientIds={[clientId]}
      enable={!on}
      subject="Este paciente"
      onDone={(summary) => {
        setNotice(summary);
        setError("");
        void load();
      }}
    />
  );

  if (!courtesy)
    return (
      <GlassCard className="p-5">
        <div className="flex flex-wrap items-center gap-2">
          <h2 className="font-semibold">Cortesia — MobiMedical</h2>
          <StatusBadge tone="neutral">Sem cortesia</StatusBadge>
        </div>
        {detail.ownPlan ? (
          <p className="mt-2 text-sm text-muted-foreground">
            O cliente já paga um plano próprio; a cortesia não muda nada para ele.
          </p>
        ) : null}
        <div className="mt-4 flex flex-wrap items-center gap-2">{toggle}</div>
        {notice ? (
          <p role="status" className="mt-3 text-sm text-muted-foreground">
            {notice}
          </p>
        ) : null}
      </GlassCard>
    );

  const active = courtesy.effectiveStatus === "ATIVA";
  const open = courtesy.status === "ATIVA";
  const status = STATUS_TEXT[courtesy.effectiveStatus];
  const reasonReady = reason.trim().length >= 3;
  const dayCount = Number(days);
  const daysReady = Number.isInteger(dayCount) && dayCount >= 1 && dayCount <= 90;

  async function run(action: ClinicCourtesyAction, done: string) {
    if (busy || !courtesy) return;
    setBusy(true);
    setNotice("");
    setError("");
    try {
      await runClinicCourtesyAction(empresaId, courtesy.courtesyId, action);
      setNotice(done);
      setReason("");
      await load();
    } catch (failure) {
      setError(clinicCourtesyErrorText(failure));
    } finally {
      setBusy(false);
    }
  }

  return (
    <GlassCard className="p-5">
      <div className="flex flex-wrap items-center gap-2">
        <h2 className="font-semibold">Cortesia — MobiMedical</h2>
        <StatusBadge tone={on ? "info" : "neutral"}>{courtesyStatusText(courtesy)}</StatusBadge>
        <StatusBadge tone={status.tone}>{status.label}</StatusBadge>
        {lsx ? <StatusBadge tone="neutral">{lsx}</StatusBadge> : null}
        {courtesy.testAccount ? <StatusBadge tone="warning">Teste</StatusBadge> : null}
      </div>
      <dl className="mt-3 grid gap-2 text-sm sm:grid-cols-2">
        <div>
          <dt className="text-muted-foreground">CPF</dt>
          <dd className="font-medium">{courtesy.cpfMasked ?? "não informado"}</dd>
        </div>
        <div>
          <dt className="text-muted-foreground">
            {courtesy.paidExternally ? "Acesso" : active ? "Cortesia até" : "Último dia"}
          </dt>
          <dd className="font-medium">
            {courtesy.paidExternally
              ? "Paga por fora (sem cobrança pela Eva)"
              : courtesyDay(courtesyLastDay(courtesy))}
          </dd>
        </div>
        {courtesy.expiryAlertAt && !courtesy.paidExternally ? (
          <div className="sm:col-span-2">
            <dt className="text-muted-foreground">Aviso de vencimento</dt>
            <dd>
              Diretoria avisada em {new Date(courtesy.expiryAlertAt).toLocaleDateString("pt-BR")}
            </dd>
          </div>
        ) : null}
        <div className="sm:col-span-2">
          <dt className="text-muted-foreground">Motivo</dt>
          <dd>{courtesy.reason}</dd>
        </div>
      </dl>
      {detail.ownPlan && detail.financialStatus === "PAGANTE" ? (
        <p className="mt-2 text-sm text-muted-foreground">
          O cliente já paga um plano próprio; a cortesia não está sendo usada.
        </p>
      ) : null}
      {!detail.enabled ? (
        <p className="mt-2 text-sm text-muted-foreground">
          A flag eva.clinic_courtesy está desligada: não dá para ativar nem estender agora.
        </p>
      ) : null}
      <div className="mt-4 flex flex-wrap items-center gap-2">{toggle}</div>
      <div className="mt-4 space-y-3">
        <Input
          aria-label="Motivo da alteração"
          placeholder="Motivo (obrigatório)"
          value={reason}
          onChange={(event) => setReason(event.target.value)}
        />
        <div className="flex flex-wrap items-center gap-2">
          {open ? (
            <>
              <Input
                aria-label="Dias a mais"
                inputMode="numeric"
                className="w-20"
                value={days}
                onChange={(event) => setDays(event.target.value.replace(/\D/g, "").slice(0, 2))}
              />
              <Button
                type="button"
                variant="outline"
                disabled={busy || !reasonReady || !daysReady || !detail.enabled}
                onClick={() =>
                  void run(
                    { kind: "extend", days: dayCount, reason },
                    `Cortesia estendida por ${dayCount} dias.`,
                  )
                }
              >
                Estender
              </Button>
              <Button
                type="button"
                disabled={busy || !reasonReady || courtesy.testAccount}
                title={courtesy.testAccount ? "Conta de teste não é cobrada" : undefined}
                onClick={() =>
                  void run(
                    { kind: "convert", reason },
                    "Convertida em cobrança: o paciente verá a contratação do plano no portal.",
                  )
                }
              >
                Converter em cobrança
              </Button>
              <Button
                type="button"
                variant="outline"
                disabled={busy || !reasonReady}
                onClick={() =>
                  void run(
                    {
                      kind: "paidExternally",
                      enabled: !courtesy.paidExternally,
                      clientId,
                      reason,
                    },
                    courtesy.paidExternally
                      ? "Deixou de ser paga por fora: a cortesia volta a ter data de fim."
                      : "Paga por fora: o acesso continua, sem cobrança pela Eva.",
                  )
                }
              >
                {courtesy.paidExternally
                  ? "Desmarcar paga por fora"
                  : "Paga por fora (sem cobrança pela Eva)"}
              </Button>
            </>
          ) : null}
          <Button
            type="button"
            variant="outline"
            disabled={busy || !reasonReady}
            onClick={() =>
              void run(
                { kind: "markTest", isTest: !courtesy.testAccount, reason },
                courtesy.testAccount
                  ? "Deixou de ser conta de teste."
                  : "Marcada como conta de teste.",
              )
            }
          >
            {courtesy.testAccount ? "Desmarcar teste" : "Marcar como teste"}
          </Button>
        </div>
        <p className="text-xs text-muted-foreground">
          Converter em cobrança encerra a cortesia agora; o paciente contrata o plano pelo portal. A
          EVA não cria cobrança sozinha.
        </p>
      </div>
      {error ? (
        <p role="alert" className="mt-3 text-sm text-destructive">
          {error}
        </p>
      ) : null}
      {notice ? (
        <p role="status" className="mt-3 text-sm text-muted-foreground">
          {notice}
        </p>
      ) : null}
      {detail.history.length ? (
        <ol className="mt-4 space-y-1 border-t border-border/60 pt-3 text-xs text-muted-foreground">
          {detail.history.map((entry, index) => (
            <li key={`${entry.occurredAt}-${index}`}>
              {new Date(entry.occurredAt).toLocaleString("pt-BR")} ·{" "}
              {ACTION_TEXT[entry.action] ?? entry.action} · {entry.reason}
            </li>
          ))}
        </ol>
      ) : null}
    </GlassCard>
  );
}
