import { useCallback, useEffect, useRef, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  normalizePatientCompanyDeclaration,
  normalizePatientCompanyCnpj,
  type PatientCompanyDeclaration,
  type PatientCompanyReference,
} from "@/lib/patient-company-reference";

export type CompanyDetails = PatientCompanyDeclaration;
export type ConfirmedCompany = { cnpj: string; details: CompanyDetails };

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

/**
 * "Sou empresa" in the sign-up: the CNPJ is looked up as a reference, the
 * patient reviews (and may edit) the data, confirms it and only then goes on
 * to the responsible person's own sign-up. `onConfirmed(null)` whenever the
 * confirmed data stops being valid (new CNPJ, edit).
 */
export default function PatientCompanyLookup({
  onConfirmed,
}: {
  onConfirmed: (company: ConfirmedCompany | null) => void;
}) {
  const [cnpj, setCnpj] = useState("");
  const [reference, setReference] = useState<PatientCompanyReference | null>(null);
  const [lookupError, setLookupError] = useState("");
  const [reviewError, setReviewError] = useState("");
  const [lookupBusy, setLookupBusy] = useState(false);
  const [details, setDetails] = useState<CompanyDetails | null>(null);
  const [editingDetails, setEditingDetails] = useState(false);
  const [editedFields, setEditedFields] = useState<Set<keyof CompanyDetails>>(() => new Set());
  const [confirmedDetails, setConfirmedDetails] = useState(false);
  const generation = useRef(0);
  const lookupAbort = useRef<AbortController | null>(null);
  const lastLookup = useRef("");
  const normalizedCnpj = (() => {
    try {
      return normalizePatientCompanyCnpj(cnpj);
    } catch {
      return "";
    }
  })();

  useEffect(
    () => () => {
      generation.current += 1;
      lookupAbort.current?.abort();
    },
    [],
  );

  const unconfirm = () => {
    setConfirmedDetails(false);
    onConfirmed(null);
  };

  const updateCnpj = (value: string) => {
    generation.current += 1;
    lookupAbort.current?.abort();
    lastLookup.current = "";
    setLookupBusy(false);
    setLookupError("");
    setReference(null);
    setDetails(null);
    setEditedFields(new Set());
    setEditingDetails(false);
    unconfirm();
    setCnpj(
      value
        .replace(/[^0-9A-Za-z]/g, "")
        .toUpperCase()
        .slice(0, 14),
    );
  };

  const lookupCompany = useCallback(
    async (force = false) => {
      if (!normalizedCnpj || lookupBusy || (!force && lastLookup.current === normalizedCnpj))
        return;
      const requestGeneration = ++generation.current;
      lastLookup.current = normalizedCnpj;
      lookupAbort.current?.abort();
      const controller = new AbortController();
      lookupAbort.current = controller;
      setLookupBusy(true);
      setLookupError("");
      setReference(null);
      // A stalled connection must not keep "Consultando…" on screen forever.
      let timedOut = false;
      const deadline = window.setTimeout(() => {
        timedOut = true;
        controller.abort();
      }, 20_000);
      try {
        const response = await fetch("/api/patient-auth/company/lookup", {
          method: "POST",
          credentials: "same-origin",
          cache: "no-store",
          headers: { "content-type": "application/json" },
          body: JSON.stringify({ cnpj: normalizedCnpj }),
          signal: controller.signal,
        });
        const result = (await response.json()) as Record<string, unknown>;
        if (!response.ok)
          throw new Error(
            response.status === 429 ? "company_lookup_limited" : "company_lookup_failed",
          );
        const rawReference = result.reference as PatientCompanyReference | undefined;
        if (
          !rawReference ||
          rawReference.source !== "YATTA_COFRE_CNPJ" ||
          rawReference.referenceOnly !== true ||
          normalizePatientCompanyCnpj(rawReference.cnpj) !== normalizedCnpj
        ) {
          throw new Error("invalid_company_reference");
        }
        const declaration = normalizePatientCompanyDeclaration({
          companyName: rawReference.companyName,
          tradeName: rawReference.tradeName,
          address: rawReference.address,
          municipality: rawReference.municipality,
          uf: rawReference.uf,
          cep: rawReference.cep,
        });
        const reduced: PatientCompanyReference = {
          cnpj: normalizedCnpj,
          ...declaration,
          source: "YATTA_COFRE_CNPJ",
          referenceOnly: true,
        };
        if (generation.current === requestGeneration) {
          setReference(reduced);
          setDetails({
            companyName: reduced.companyName,
            tradeName: reduced.tradeName,
            address: reduced.address,
            municipality: reduced.municipality,
            uf: reduced.uf,
            cep: reduced.cep,
          });
          setEditedFields(new Set());
          setConfirmedDetails(false);
        }
      } catch (failure) {
        if ((!controller.signal.aborted || timedOut) && generation.current === requestGeneration) {
          setLookupError(
            failure instanceof Error && failure.message === "company_lookup_limited"
              ? "Muitas consultas de CNPJ seguidas. Aguarde alguns minutos e tente de novo."
              : timedOut
                ? "A consulta do CNPJ demorou demais. Confira sua internet e tente de novo."
                : "Não foi possível consultar o CNPJ agora. Confira o número e tente novamente.",
          );
        }
      } finally {
        window.clearTimeout(deadline);
        if (generation.current === requestGeneration) setLookupBusy(false);
      }
    },
    [lookupBusy, normalizedCnpj],
  );

  useEffect(() => {
    if (!normalizedCnpj || reference || lookupBusy || lookupError) return;
    const timer = window.setTimeout(() => void lookupCompany(), 250);
    return () => window.clearTimeout(timer);
  }, [lookupCompany, lookupBusy, lookupError, normalizedCnpj, reference]);

  const confirmDetails = () => {
    try {
      if (!reference || reference.cnpj !== normalizedCnpj)
        throw new Error("company_reference_stale");
      setDetails(normalizePatientCompanyDeclaration(details));
      setReviewError("");
      setEditingDetails(false);
      setConfirmedDetails(true);
    } catch {
      setReviewError("Confira a razão social, UF e CEP antes de continuar.");
      unconfirm();
    }
  };

  const advance = () => {
    try {
      if (!reference || reference.cnpj !== normalizedCnpj || !confirmedDetails)
        throw new Error("company_review_incomplete");
      onConfirmed({ cnpj: normalizedCnpj, details: normalizePatientCompanyDeclaration(details) });
    } catch {
      setReviewError("Confira a razão social, UF e CEP antes de continuar.");
      unconfirm();
    }
  };

  return (
    <div className="space-y-3">
      <p className="text-sm text-muted-foreground">
        A empresa continua vinculada a um cadastro de paciente pessoa física. Informe o CNPJ para
        consultar dados cadastrais de referência.
      </p>
      <label className="block text-sm font-medium" htmlFor="patient-company-cnpj">
        CNPJ
      </label>
      <Input
        id="patient-company-cnpj"
        inputMode="text"
        autoComplete="off"
        maxLength={18}
        placeholder="00.000.000/0000-00"
        value={formatCnpj(cnpj)}
        aria-invalid={lookupError ? true : undefined}
        onChange={(event) => updateCnpj(event.target.value)}
      />
      <Button
        type="button"
        variant="outline"
        disabled={!normalizedCnpj || lookupBusy}
        onClick={() => void lookupCompany(true)}
      >
        {lookupBusy
          ? "Consultando…"
          : reference
            ? "Consultar novamente"
            : "Tentar consulta novamente"}
      </Button>
      {lookupError ? <p role="alert">{lookupError}</p> : null}
      {reference && details ? (
        <div className="space-y-3" aria-label="Revisão dos dados da empresa">
          <p className="text-xs text-muted-foreground">
            Dados consultados como referência. Se você editar algum campo, ele ficará identificado
            como informado por você e não será validado pela consulta.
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
              {editedFields.has(key) ? (
                <span className="ml-1 text-muted-foreground">(informado por você)</span>
              ) : null}
              <Input
                value={details[key] ?? ""}
                readOnly={!editingDetails}
                onChange={(event) => {
                  setDetails({ ...details, [key]: event.target.value });
                  setEditedFields((current) => new Set(current).add(key));
                  unconfirm();
                  setReviewError("");
                }}
              />
            </label>
          ))}
          {editingDetails ? (
            <Button type="button" onClick={confirmDetails}>
              Confirmar dados editados
            </Button>
          ) : confirmedDetails ? (
            <Button
              type="button"
              variant="outline"
              onClick={() => {
                setEditingDetails(true);
                unconfirm();
              }}
            >
              Editar
            </Button>
          ) : (
            <div className="flex flex-wrap gap-2">
              <Button type="button" onClick={confirmDetails}>
                Confirmar dados
              </Button>
              <Button type="button" variant="outline" onClick={() => setEditingDetails(true)}>
                Editar
              </Button>
            </div>
          )}
          {reviewError ? <p role="alert">{reviewError}</p> : null}
          {confirmedDetails ? (
            <>
              <p className="text-xs text-muted-foreground">
                Empresa selecionada para solicitar validação. Isso não altera o titular pessoa
                física.
              </p>
              <Button type="button" className="min-h-12 w-full" onClick={advance}>
                Avançar
              </Button>
            </>
          ) : null}
        </div>
      ) : null}
    </div>
  );
}
