import { useState, type FormEvent } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { supabase } from "@/integrations/supabase/client";

const TEST_TARGETS = [
  { id: "642b0f3a-48e5-489c-997f-b3cc9ef6d3a0", name: "Ederson" },
  { id: "25214032-b9b5-4e06-bb38-861ff0965660", name: "Gabriel" },
  { id: "1d4c16ba-7a0d-483a-9f48-02e0259243fb", name: "Michael" },
] as const;

type ResetReceipt = { stage?: unknown };

function responseMessage(status: number, ok: boolean, receipt: ResetReceipt | null) {
  if (status === 401) return "A sessão atual não autorizou esta ação.";
  if (status === 403) return "Esta ação não está autorizada para a sessão atual.";
  if (status === 409 || status === 423) return "A solicitação foi bloqueada e não foi concluída.";
  if (ok && receipt?.stage === "PENDING")
    return "Solicitação recebida e ainda pendente. O reset não foi confirmado.";
  if (ok && receipt?.stage === "COMPLETED") return "Reset de teste concluído.";
  return "Não foi possível confirmar o resultado do reset.";
}

export default function PatientTestResetPanel() {
  const [targetId, setTargetId] = useState("");
  const [reason, setReason] = useState("");
  const [confirmed, setConfirmed] = useState(false);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState("");
  const selectedTarget = TEST_TARGETS.find((target) => target.id === targetId);

  const submit = async (event: FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (
      !TEST_TARGETS.some((target) => target.id === targetId) ||
      reason.trim().length < 8 ||
      !confirmed ||
      busy
    )
      return;

    setBusy(true);
    setMessage("");
    try {
      const { data, error } = await supabase.auth.getSession();
      const token = data.session?.access_token;
      if (error || !token) {
        setMessage("Não foi possível confirmar a sessão atual.");
        return;
      }
      const response = await fetch("/api/patient-test-reset", {
        method: "POST",
        cache: "no-store",
        headers: {
          Authorization: `Bearer ${token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ targetId, reason: reason.trim(), confirmed: true }),
      });
      const receipt = (await response.json().catch(() => null)) as ResetReceipt | null;
      setMessage(responseMessage(response.status, response.ok, receipt));
      if (response.ok && receipt?.stage === "COMPLETED") {
        setReason("");
        setConfirmed(false);
      }
    } catch {
      setMessage("Não foi possível confirmar o resultado do reset.");
    } finally {
      setBusy(false);
    }
  };

  return (
    <section
      className="space-y-4 rounded-xl border border-amber-500/40 bg-amber-500/5 p-5"
      aria-labelledby="patient-test-reset-title"
    >
      <div>
        <h2 id="patient-test-reset-title" className="font-semibold">
          Reset controlado de contas de teste
        </h2>
        <p className="mt-1 text-sm text-muted-foreground">
          A ação é individual e auditada. Não remove registros nem aciona WhatsApp, cobrança, OTP ou
          provider.
        </p>
        <p className="mt-1 text-sm font-medium text-amber-900 dark:text-amber-200">
          O acesso antigo e o PIN serão revogados de forma irreversível; o histórico de auditoria
          será preservado. Será necessário cadastrar novamente.
        </p>
      </div>
      <div className="flex flex-wrap gap-2" aria-label="Contas de teste permitidas">
        {TEST_TARGETS.map((target) => (
          <Button
            key={target.id}
            type="button"
            variant={targetId === target.id ? "default" : "outline"}
            disabled={busy}
            aria-pressed={targetId === target.id}
            onClick={() => {
              setTargetId(target.id);
              setReason("");
              setConfirmed(false);
              setMessage("");
            }}
          >
            Selecionar {target.name}
          </Button>
        ))}
      </div>
      {targetId ? (
        <form className="space-y-3" onSubmit={(event) => void submit(event)}>
          <p className="text-sm font-medium">Alvo selecionado: {selectedTarget?.name}</p>
          <label className="block space-y-1 text-sm">
            <span>Motivo do reset</span>
            <Input
              value={reason}
              minLength={8}
              maxLength={300}
              disabled={busy}
              onChange={(event) => setReason(event.target.value)}
              required
            />
          </label>
          <p className="text-xs text-muted-foreground">
            Informe o motivo com pelo menos 8 caracteres (desconsiderando espaços) e no máximo 300.
          </p>
          <label className="flex items-start gap-2 text-sm">
            <input
              type="checkbox"
              checked={confirmed}
              disabled={busy}
              onChange={(event) => setConfirmed(event.target.checked)}
            />
            <span>Confirmo o reset somente da conta de teste {selectedTarget?.name}.</span>
          </label>
          <Button type="submit" disabled={busy || reason.trim().length < 8 || !confirmed}>
            {busy ? "Processando…" : "Executar reset de teste"}
          </Button>
        </form>
      ) : null}
      {message ? (
        <p role="status" aria-live="polite">
          {message}
        </p>
      ) : null}
    </section>
  );
}
