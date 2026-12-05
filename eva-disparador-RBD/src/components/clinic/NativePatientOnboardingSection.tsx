import { useEffect, useRef, useState } from "react";
import { useQuery, useQueryClient } from "@tanstack/react-query";
import { useAuth } from "@/hooks/useAuth";
import { supabase } from "@/integrations/supabase/client";
import { GlassCard } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";

type Context = {
  empresaId: string;
  productId: string;
  contractId: string;
  consentVersion: string | null;
  consentDocumentUrl: string | null;
  onboardingId: string | null;
  status: string;
};
type Registration = { onboardingId: string; status: string };

export function NativePatientOnboardingSection() {
  const { user } = useAuth();
  const query = useQuery({
    queryKey: ["native-patient-context", user?.id],
    enabled: Boolean(user?.id),
    retry: false,
    queryFn: async (): Promise<Context[]> => {
      const { data, error } = await supabase.functions.invoke("eva-clinic-patient-onboarding", {
        body: { action: "context" },
      });
      if (error || !Array.isArray(data?.contexts))
        throw new Error(
          "Não foi possível conferir seu cadastro. Confirme o e-mail da sua conta e tente atualizar.",
        );
      return data.contexts;
    },
  });
  const [contractId, setContractId] = useState("");
  const selected =
    query.data?.find((context) => context.contractId === contractId) ??
    (query.data?.length === 1 ? query.data[0] : undefined);
  return (
    <GlassCard className="space-y-3 p-5" as="section" aria-labelledby="native-patient-title">
      <h2 id="native-patient-title" className="font-semibold">
        Concluir meu acesso MobiMedical
      </h2>
      {query.isPending ? <p role="status">Conferindo seu acesso…</p> : null}
      {query.isError ? (
        <p role="alert" className="text-sm">
          {query.error.message}
        </p>
      ) : null}
      {!query.isPending && !query.isError && query.data?.length === 0 ? (
        <p className="text-sm text-muted-foreground">
          Ainda não encontramos uma venda vinculada ao e-mail confirmado desta conta. Peça à equipe
          para conferir o cadastro da compra; não é necessário criar outra conta.
        </p>
      ) : null}
      {(query.data?.length ?? 0) > 1 ? (
        <label className="block space-y-1 text-sm">
          Selecione o contrato
          <select
            aria-label="Contrato MobiMedical"
            className="block w-full rounded-md border bg-background p-2"
            value={contractId}
            onChange={(event) => setContractId(event.target.value)}
          >
            <option value="">Selecione</option>
            {query.data?.map((context, index) => (
              <option key={context.contractId} value={context.contractId}>
                Contrato {index + 1} · {context.contractId.slice(-8)}
              </option>
            ))}
          </select>
        </label>
      ) : null}
      {selected ? (
        <NativePatientRegistration key={`${user?.id}:${selected.contractId}`} context={selected} />
      ) : null}
      <Button variant="outline" disabled={query.isFetching} onClick={() => void query.refetch()}>
        Atualizar cadastro
      </Button>
    </GlassCard>
  );
}

function NativePatientRegistration({ context }: { context: Context }) {
  const cache = useQueryClient();
  const [cpf, setCpf] = useState("");
  const [acknowledged, setAcknowledged] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [registration, setRegistration] = useState<Registration | null>(() =>
    context.onboardingId ? { onboardingId: context.onboardingId, status: context.status } : null,
  );
  const [requestIdentity] = useState(() => ({
    key: crypto.randomUUID(),
    consentedAt: new Date().toISOString(),
  }));
  const alive = useRef(true);
  useEffect(() => {
    alive.current = true;
    return () => {
      alive.current = false;
    };
  }, []);
  const status = registration?.status ?? context.status;
  const run = async (action: "register" | "provision" | "reconcile") => {
    if (
      busy ||
      (action !== "reconcile" && !acknowledged) ||
      (action === "register" &&
        (!context.consentVersion || !context.consentDocumentUrl || !/^\d{11}$/.test(cpf)))
    )
      return;
    setBusy(true);
    setError("");
    try {
      const body =
        action === "register"
          ? {
              action,
              empresa_id: context.empresaId,
              product_id: context.productId,
              contract_id: context.contractId,
              consent_version: context.consentVersion,
              consented_at: requestIdentity.consentedAt,
              cpf_digits: cpf,
              idempotency_key: requestIdentity.key,
            }
          : {
              action,
              onboarding_id: registration?.onboardingId,
              acknowledge_provider_effect: true,
            };
      const { data, error: failed } = await supabase.functions.invoke(
        "eva-clinic-patient-onboarding",
        { body },
      );
      if (!alive.current) return;
      if (failed || typeof data?.onboardingId !== "string")
        throw new Error(
          "Cadastro não confirmado. Confira os dados e a liberação operacional com a equipe MobiMedical.",
        );
      const next = data.status ?? (data.outcome === "REPLAYED" ? "VERIFIED" : data.outcome);
      if (
        ![
          "READY_TO_PROVISION",
          "CLAIMED",
          "IN_PROGRESS",
          "VERIFIED",
          "UNKNOWN",
          "NOT_READY",
        ].includes(next)
      )
        throw new Error("Resposta de cadastro não reconhecida. Solicite conferência à equipe.");
      setRegistration({ onboardingId: data.onboardingId, status: next });
      setCpf("");
      await Promise.all([
        cache.invalidateQueries({ queryKey: ["eva-client-health"] }),
        cache.invalidateQueries({ queryKey: ["native-patient-context"] }),
      ]);
    } catch (failure) {
      if (alive.current)
        setError(
          failure instanceof Error ? failure.message : "Não foi possível confirmar o cadastro.",
        );
    } finally {
      if (alive.current) setBusy(false);
    }
  };
  if (status === "VERIFIED")
    return (
      <p role="status" className="text-sm">
        Cadastro conferido. Consulte abaixo a disponibilidade do seu atendimento.
      </p>
    );
  if (["UNKNOWN", "CLAIMED", "IN_PROGRESS"].includes(status))
    return (
      <div className="space-y-2">
        <p role="status" className="text-sm">
          A ativação anterior está em conferência. Não envie outro cadastro; consulte o resultado
          existente na clínica.
        </p>
        <Button variant="outline" disabled={busy} onClick={() => void run("reconcile")}>
          {busy ? "Consultando…" : "Conferir ativação anterior"}
        </Button>
        {error ? (
          <p role="alert" className="text-sm">
            {error}
          </p>
        ) : null}
      </div>
    );
  return (
    <div className="space-y-3">
      {status === "NOT_READY" ? (
        <p role="status" className="text-sm">
          A ativação aguarda o pagamento recebido e a liberação operacional. Confira essas etapas
          com a equipe antes de tentar novamente.
        </p>
      ) : null}
      {!context.consentVersion || !context.consentDocumentUrl ? (
        <p role="status" className="text-sm">
          A equipe precisa publicar a versão aprovada dos termos de cadastro antes de liberar esta
          etapa.
        </p>
      ) : (
        <>
          <a
            href={context.consentDocumentUrl}
            target="_blank"
            rel="noopener noreferrer"
            className="text-sm underline"
          >
            Ler os termos de cadastro — versão {context.consentVersion}
          </a>
          {!registration ? (
            <label className="block space-y-1 text-sm">
              CPF do titular da compra
              <Input
                aria-label="CPF do titular"
                inputMode="numeric"
                autoComplete="off"
                value={cpf}
                maxLength={14}
                disabled={busy}
                onChange={(event) => setCpf(event.target.value.replace(/\D/g, "").slice(0, 11))}
              />
            </label>
          ) : null}
          <label className="flex items-start gap-2 text-sm">
            <input
              type="checkbox"
              checked={acknowledged}
              disabled={busy}
              onChange={(event) => setAcknowledged(event.target.checked)}
            />
            Confirmo os dados e solicito a vinculação do meu cadastro MobiMedical, conforme os
            termos de cadastro versão {context.consentVersion}.
          </label>
          <p className="text-xs text-muted-foreground">
            A primeira etapa confere sua identidade na EVA. A ativação envia apenas os dados
            necessários à clínica; não cria cobrança nem inicia consulta.
          </p>
          <Button
            disabled={busy || !acknowledged || (!registration && cpf.length !== 11)}
            onClick={() => void run(registration ? "provision" : "register")}
          >
            {busy
              ? "Conferindo…"
              : registration
                ? "Solicitar ativação na clínica"
                : "Conferir e vincular meu cadastro"}
          </Button>
        </>
      )}
      {error ? (
        <p role="alert" className="text-sm text-destructive">
          {error}
        </p>
      ) : null}
    </div>
  );
}
