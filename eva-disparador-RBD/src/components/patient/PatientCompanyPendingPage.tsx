import { useEffect, useRef, useState } from "react";
import { Link, Navigate } from "react-router-dom";
import { Button, buttonVariants } from "@/components/ui/button";
import { MOBIMEDICAL_RECEPTIVE_PHONE } from "@/lib/mobimedical-contact";
import { Input } from "@/components/ui/input";
import { usePatientAuth } from "@/hooks/usePatientAuth";
import { patientAuthRequest } from "@/lib/patient-auth-client";
import { isValidCpf } from "@/lib/patient-plan-selection";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import {
  normalizePatientCompanyDeclaration,
  normalizePatientCompanyCnpj,
  type PatientCompanyDeclaration,
  type PatientCompanyReference,
} from "@/lib/patient-company-reference";
import { PatientAuthLayout } from "@/components/patient/PatientAuthLayout";
import {
  normalizePatientCompanyBilling,
  patientCompanyBillingText,
} from "@/lib/patient-company-billing";

type CompanyRequest = {
  id: string;
  cnpj: string;
  status: "PENDING_DOCUMENTS";
  requiredDocuments: string[];
  createdAt: string;
  /** Faturado (pós-pago) decidido pela Diretoria; null = não consultado. */
  billingAuthorization?: unknown;
};

// Customer-initiated link to the public receptive channel; no CNPJ in the URL.
const COMPANY_SUPPORT_URL =
  `https://wa.me/${MOBIMEDICAL_RECEPTIVE_PHONE}?text=` +
  encodeURIComponent(
    "Olá! Pedi o cadastro da minha empresa no portal do paciente MobiMedical e quero enviar os documentos.",
  );

/**
 * The request has no upload or approval step in the portal yet, so the page
 * must not end here: the patient sends the documents to the team, which
 * checks them and offers the company plan (PIX, or invoiced with C-Level approval).
 */
function CompanyNextStep() {
  return (
    <div className="space-y-3 rounded-lg border border-border bg-muted p-3 text-sm leading-6">
      <h3 className="font-semibold">Próximo passo</h3>
      <ol className="list-decimal space-y-1 pl-5">
        <li>Chame a equipe MobiMedical no WhatsApp e envie os documentos acima.</li>
        <li>Um consultor confere o contrato social e confirma quem é o responsável legal.</li>
        <li>
          Depois, ele mostra as opções para a empresa e envia a proposta para você aceitar aqui no
          portal.
        </li>
      </ol>
      <a
        className={buttonVariants()}
        href={COMPANY_SUPPORT_URL}
        target="_blank"
        rel="noopener noreferrer"
      >
        Enviar documentos pelo WhatsApp
      </a>
      <p className="text-muted-foreground">
        Enquanto isso, você continua usando o portal com o seu CPF normalmente.
      </p>
    </div>
  );
}

function formatCnpj(value: string) {
  const chars = value
    .replace(/[^0-9A-Za-z]/g, "")
    .toUpperCase()
    .slice(0, 14);
  return chars
    .replace(/^(.{2})(.)/, "$1.$2")
    .replace(/^(.{2})\.(.{3})(.)/, "$1.$2.$3")
    .replace(/^(.{2})\.(.{3})\.(.{3})(.)/, "$1.$2.$3/$4")
    .replace(/\/(.{4})(.)/, "/$1-$2");
}

const requiredDocumentLabels: Record<string, string> = {
  latest_articles_of_association: "Contrato social mais recente",
  mobimedical_adherence_term: "Termo de adesão MobiMedical",
  mobimedical_contract: "Contrato MobiMedical",
};

export default function PatientCompanyPendingPage() {
  const auth = usePatientAuth();
  const ownerId = auth?.session.user?.id ?? null;
  const ownerIdRef = useRef(ownerId);
  ownerIdRef.current = ownerId;
  const [requests, setRequests] = useState<CompanyRequest[]>([]);
  const [requestOwnerId, setRequestOwnerId] = useState<string | null>(null);
  const [cnpj, setCnpj] = useState("");
  const [responsibleCpf, setResponsibleCpf] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [notice, setNotice] = useState("");
  const [lookupBusy, setLookupBusy] = useState(false);
  const [companyName, setCompanyName] = useState("");
  const [reference, setReference] = useState<PatientCompanyReference | null>(null);
  const [details, setDetails] = useState<Pick<
    PatientCompanyReference,
    "companyName" | "tradeName" | "address" | "municipality" | "uf" | "cep"
  > | null>(null);
  const [editing, setEditing] = useState(false);
  const [editedFields, setEditedFields] = useState<Set<keyof NonNullable<typeof details>>>(
    () => new Set(),
  );
  const [confirmed, setConfirmed] = useState(false);
  const [advanced, setAdvanced] = useState(false);
  const [reviewError, setReviewError] = useState("");
  const lookupGeneration = useRef(0);
  const lookupAbort = useRef<AbortController | null>(null);
  const visibleRequests = requestOwnerId === ownerId ? requests : [];
  const loadRequests = async (forOwnerId: string) => {
    const result = await patientAuthRequest<{ requests: CompanyRequest[] }>("/company/requests", {
      action: "list",
    });
    if (ownerIdRef.current === forOwnerId) {
      setRequests(Array.isArray(result.requests) ? result.requests : []);
      setRequestOwnerId(forOwnerId);
    }
  };

  useEffect(() => {
    setRequests([]);
    setRequestOwnerId(null);
    setError("");
    setNotice("");
    setCnpj("");
    setResponsibleCpf("");
    setCompanyName("");
    setReference(null);
    setDetails(null);
    setEditedFields(new Set());
    setConfirmed(false);
    setAdvanced(false);
    setEditing(false);
    lookupGeneration.current += 1;
    lookupAbort.current?.abort();
    if (!ownerId || auth?.session.state !== "authenticated" || !auth.session.pinConfigured) return;
    let active = true;
    void patientAuthRequest<{ requests: CompanyRequest[] }>("/company/requests", { action: "list" })
      .then((result) => {
        if (active && ownerIdRef.current === ownerId) {
          setRequests(Array.isArray(result.requests) ? result.requests : []);
          setRequestOwnerId(ownerId);
        }
      })
      .catch(() => {
        if (active) setError("Não foi possível carregar suas solicitações de empresa.");
      });
    return () => {
      active = false;
    };
  }, [ownerId, auth?.session.state, auth?.session.pinConfigured]);

  useEffect(
    () => () => {
      lookupGeneration.current += 1;
      lookupAbort.current?.abort();
    },
    [],
  );

  const normalizedCnpj = (() => {
    try {
      return normalizePatientCompanyCnpj(cnpj);
    } catch {
      return "";
    }
  })();

  const lookup = async () => {
    if (!normalizedCnpj || lookupBusy) return;
    const requestedCnpj = normalizedCnpj;
    const generation = ++lookupGeneration.current;
    lookupAbort.current?.abort();
    const controller = new AbortController();
    lookupAbort.current = controller;
    setLookupBusy(true);
    setError("");
    setCompanyName("");
    setReference(null);
    setDetails(null);
    setEditedFields(new Set());
    setConfirmed(false);
    setAdvanced(false);
    try {
      const response = await fetch("/api/patient-auth/company/lookup", {
        method: "POST",
        credentials: "same-origin",
        cache: "no-store",
        headers: { "content-type": "application/json" },
        body: JSON.stringify({ cnpj: requestedCnpj }),
        signal: controller.signal,
      });
      const result = (await response.json()) as { reference?: PatientCompanyReference };
      if (!response.ok) throw new Error("company_lookup_failed");
      if (
        !result.reference ||
        normalizePatientCompanyCnpj(result.reference.cnpj) !== requestedCnpj ||
        result.reference.source !== "YATTA_COFRE_CNPJ" ||
        result.reference.referenceOnly !== true
      )
        throw new Error("company_lookup_failed");
      const declaration = normalizePatientCompanyDeclaration({
        companyName: result.reference.companyName,
        tradeName: result.reference.tradeName,
        address: result.reference.address,
        municipality: result.reference.municipality,
        uf: result.reference.uf,
        cep: result.reference.cep,
      });
      const validatedReference: PatientCompanyReference = {
        ...declaration,
        cnpj: normalizedCnpj,
        source: "YATTA_COFRE_CNPJ",
        referenceOnly: true,
      };
      if (lookupGeneration.current === generation && normalizedCnpj === requestedCnpj) {
        setReference(validatedReference);
        setCompanyName(declaration.companyName);
        setDetails(declaration);
      }
    } catch {
      if (!controller.signal.aborted && lookupGeneration.current === generation) {
        setError("Não foi possível consultar o CNPJ agora. Confira o número e tente novamente.");
      }
    } finally {
      if (lookupGeneration.current === generation) setLookupBusy(false);
    }
  };

  const updateCnpj = (value: string) => {
    lookupGeneration.current += 1;
    lookupAbort.current?.abort();
    setLookupBusy(false);
    setCnpj(
      value
        .replace(/[^0-9A-Za-z]/g, "")
        .toUpperCase()
        .slice(0, 14),
    );
    setCompanyName("");
    setReference(null);
    setDetails(null);
    setEditedFields(new Set());
    setEditing(false);
    setConfirmed(false);
    setAdvanced(false);
    setResponsibleCpf("");
    setReviewError("");
    setError("");
    setNotice("");
  };

  const confirmDetails = () => {
    try {
      if (!reference || reference.cnpj !== normalizedCnpj) throw new Error("stale_reference");
      setDetails(normalizePatientCompanyDeclaration(details));
      setConfirmed(true);
      setEditing(false);
      setReviewError("");
    } catch {
      setConfirmed(false);
      setAdvanced(false);
      setReviewError("Confira a razão social, UF e CEP antes de continuar.");
    }
  };

  const submit = async (event: React.FormEvent<HTMLFormElement>) => {
    event.preventDefault();
    if (
      !ownerId ||
      !normalizedCnpj ||
      reference?.cnpj !== normalizedCnpj ||
      !confirmed ||
      !advanced ||
      !isValidCpf(responsibleCpf)
    ) {
      setError("Informe um CNPJ válido e o CPF válido do responsável pela solicitação.");
      return;
    }
    let companyDetails: PatientCompanyDeclaration;
    try {
      companyDetails = normalizePatientCompanyDeclaration(details);
    } catch {
      setError("Confira os dados da empresa antes de enviar a solicitação.");
      setConfirmed(false);
      setAdvanced(false);
      return;
    }
    const submitOwnerId = ownerId;
    setBusy(true);
    setError("");
    setNotice("");
    try {
      const submitted = await patientAuthRequest<{ request?: CompanyRequest }>(
        "/company/requests",
        {
          action: "submit",
          cnpj: normalizedCnpj,
          responsibleCpf,
          companyDetails,
        },
      );
      if (ownerIdRef.current !== submitOwnerId) return;
      if (submitted.request) {
        setRequests((current) => [
          submitted.request!,
          ...current.filter((item) => item.id !== submitted.request!.id),
        ]);
        setRequestOwnerId(submitOwnerId);
      }
      try {
        await loadRequests(submitOwnerId);
      } catch {
        // The submit receipt already confirms the request; a list refresh is best-effort.
      }
      setNotice("Solicitação enviada para análise documental. Ela ainda não está aprovada.");
      setCnpj("");
      setResponsibleCpf("");
      setCompanyName("");
      setReference(null);
      setDetails(null);
      setEditedFields(new Set());
      setConfirmed(false);
      setAdvanced(false);
    } catch {
      setError("Não foi possível enviar a solicitação. Confira os dados e tente novamente.");
    } finally {
      setBusy(false);
    }
  };

  if (auth?.session.state !== "authenticated" || !auth.session.pinConfigured) {
    return <Navigate to="/login" replace />;
  }

  return (
    <PatientAuthLayout wide>
      <main className="patient-auth-main">
        <header className="space-y-2">
          <p className="text-sm text-muted-foreground">Portal do paciente · Pessoa física</p>
          <h1 className="text-2xl font-semibold">Solicitações de empresa</h1>
          <p className="text-sm leading-6 text-muted-foreground">
            Esta solicitação é vinculada ao seu cadastro de paciente pessoa física. A verificação do
            responsável depende do contrato social mais recente. Enquanto estiver pendente, ela não
            libera atendimento, consulta ou acesso de gestão.
          </p>
        </header>

        {visibleRequests.map((request) => (
          <section key={request.id} className="space-y-3 rounded-xl border border-border p-4">
            <h2 className="font-semibold">Empresa com documentação pendente</h2>
            <p className="text-sm">CNPJ: {formatCnpj(request.cnpj)}</p>
            <p className="text-sm text-muted-foreground">
              Situação: aguardando conferência do contrato social mais recente e identificação do
              responsável legal.
            </p>
            <ul className="list-disc space-y-1 pl-5 text-sm">
              {request.requiredDocuments.map((document) => (
                <li key={document}>{requiredDocumentLabels[document] ?? "Documento necessário"}</li>
              ))}
            </ul>
            <p className="text-sm" data-testid="company-billing-authorization">
              {patientCompanyBillingText(
                normalizePatientCompanyBilling(request.billingAuthorization),
              )}
            </p>
            <CompanyNextStep />
          </section>
        ))}

        {visibleRequests.length === 0 ? (
          <form
            className="space-y-4 rounded-xl border border-border p-4"
            onSubmit={(event) => void submit(event)}
          >
            <h2 className="font-semibold">Iniciar solicitação</h2>
            <label className="block space-y-2 text-sm font-medium" htmlFor="pending-company-cnpj">
              CNPJ
              <Input
                id="pending-company-cnpj"
                inputMode="text"
                autoComplete="off"
                maxLength={18}
                placeholder="00.000.000/0000-00"
                value={formatCnpj(cnpj)}
                disabled={busy}
                onChange={(event) => updateCnpj(event.target.value)}
              />
            </label>
            <Button
              type="button"
              disabled={!normalizedCnpj || lookupBusy || busy}
              onClick={() => void lookup()}
            >
              {lookupBusy ? "Consultando…" : "Consultar CNPJ"}
            </Button>
            {companyName && details && reference ? (
              <section
                className="space-y-3 rounded-lg border border-border p-3"
                aria-label="Revisão dos dados da empresa"
              >
                <p className="text-xs text-muted-foreground">
                  Dados consultados como referência. Dados editados são informados por você e não
                  foram verificados pela consulta.
                </p>
                {(
                  [
                    ["companyName", "Razão social"],
                    ["tradeName", "Nome fantasia"],
                    ["address", "Logradouro"],
                    ["municipality", "Município"],
                    ["uf", "UF"],
                    ["cep", "CEP"],
                  ] as const
                ).map(([key, label]) => (
                  <label key={key} className="block space-y-1 text-sm font-medium">
                    {label}
                    {editedFields.has(key) ? " (informado por você)" : ""}
                    <Input
                      value={details[key] ?? ""}
                      readOnly={!editing}
                      disabled={busy}
                      onChange={(event) => {
                        setDetails({ ...details, [key]: event.target.value });
                        setEditedFields((current) => new Set(current).add(key));
                        setConfirmed(false);
                        setAdvanced(false);
                        setReviewError("");
                      }}
                    />
                  </label>
                ))}
                {editing ? (
                  <Button type="button" onClick={confirmDetails} disabled={busy}>
                    Confirmar dados editados
                  </Button>
                ) : confirmed ? (
                  <Button
                    type="button"
                    variant="outline"
                    onClick={() => {
                      setEditing(true);
                      setConfirmed(false);
                      setAdvanced(false);
                    }}
                    disabled={busy}
                  >
                    Editar
                  </Button>
                ) : (
                  <div className="flex gap-2">
                    <Button type="button" onClick={confirmDetails} disabled={busy}>
                      Confirmar dados
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => setEditing(true)}
                      disabled={busy}
                    >
                      Editar
                    </Button>
                  </div>
                )}
                {reviewError ? <p role="alert">{reviewError}</p> : null}
                {confirmed && !advanced ? (
                  <Button type="button" onClick={() => setAdvanced(true)} disabled={busy}>
                    Avançar
                  </Button>
                ) : null}
              </section>
            ) : null}
            {advanced ? (
              <label className="block space-y-2 text-sm font-medium" htmlFor="pending-company-cpf">
                CPF do responsável pela solicitação
                <Input
                  id="pending-company-cpf"
                  inputMode="numeric"
                  autoComplete="off"
                  maxLength={14}
                  placeholder="000.000.000-00"
                  value={formatCpf(responsibleCpf)}
                  disabled={busy}
                  onChange={(event) => setResponsibleCpf(cpfDigits(event.target.value))}
                />
              </label>
            ) : null}
            {advanced ? (
              <Button
                type="submit"
                disabled={
                  busy ||
                  !companyName ||
                  reference?.cnpj !== normalizedCnpj ||
                  !confirmed ||
                  !advanced ||
                  !isValidCpf(responsibleCpf)
                }
              >
                {busy ? "Enviando…" : "Enviar solicitação"}
              </Button>
            ) : null}
          </form>
        ) : null}

        {notice ? <p role="status">{notice}</p> : null}
        {error ? <p role="alert">{error}</p> : null}
        <Link to="/cliente/saude" className="inline-block underline">
          Voltar ao portal do paciente
        </Link>
      </main>
    </PatientAuthLayout>
  );
}
