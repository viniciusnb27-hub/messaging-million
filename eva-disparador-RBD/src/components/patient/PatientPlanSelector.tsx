import { useRef, useState } from "react";
import { cpfDigits, formatCpf } from "@/lib/patient-document-format";
import { formatPatientPhone, patientPhoneDigits } from "@/lib/patient-phone-format";
import { forgetChosenPatientPlan, readChosenPatientPlan } from "@/lib/patient-public-plans";
import {
  normalizePatientPlanSelection,
  PATIENT_PLAN_OPTIONS,
  type PatientPlanCode,
  type PatientPlanCompany,
} from "@/lib/patient-plan-selection";

type Props = {
  onSubmit: (selection: {
    planCode: PatientPlanCode;
    dependentCpfs: string[];
    /** Celular de cada dependente (obrigatório junto com o CPF), na mesma ordem dos CPFs. */
    dependentPhones: string[];
    company?: PatientPlanCompany;
    /** Plano anual (20261024270600): the 12-month price the holder saw. */
    annualTotalCents?: number;
    /** Só com cardEnabled: cartão recorrente pela fatura do Asaas. */
    paymentMethod?: "CREDIT_CARD";
  }) => Promise<void>;
  disabled?: boolean;
  submitting?: boolean;
  holderCpf?: string;
  availablePlans?: readonly PatientPlanCode[];
  /** Prices from the approved catalogue; the built-in list is only a fallback. */
  catalog?: readonly {
    planCode: PatientPlanCode;
    amountCents: number;
    /** Set only when the server sells this plan as annual. */
    annualCents?: number | null;
  }[];
  /** Flag eva.pagamento_cartao: oferece cartão de crédito recorrente além do PIX. */
  cardEnabled?: boolean;
  /** Flag eva.checkout_tela_unica: plano, dados e pagamento numa tela só, em três passos. */
  singleScreen?: boolean;
};

export default function PatientPlanSelector({
  onSubmit,
  disabled = false,
  submitting = false,
  holderCpf,
  availablePlans,
  catalog,
  cardEnabled = false,
  singleScreen = false,
}: Props) {
  // A plan chosen on the public page ("Começar") starts selected, if it is offered here.
  const [chosen] = useState(() => {
    const code = readChosenPatientPlan();
    return code && (!availablePlans || availablePlans.includes(code)) ? code : null;
  });
  const [planCode, setPlanCode] = useState<PatientPlanCode>(
    // Individual may be withheld from the catalogue: never start on a disabled plan.
    chosen ?? availablePlans?.[0] ?? "INDIVIDUAL",
  );
  const amountOf = (item: { planCode: PatientPlanCode; amountCents: number }) =>
    catalog?.find((plan) => plan.planCode === item.planCode)?.amountCents ?? item.amountCents;
  const [cpfs, setCpfs] = useState<string[]>([]);
  const [phones, setPhones] = useState<string[]>([]);
  const [cnpj, setCnpj] = useState("");
  const [companyName, setCompanyName] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [annual, setAnnual] = useState(false);
  const [ownSubmitting, setOwnSubmitting] = useState(false);
  const [paymentMethod, setPaymentMethod] = useState<"PIX" | "CREDIT_CARD">("PIX");
  const submittingRef = useRef(false);
  const option = PATIENT_PLAN_OPTIONS.find((item) => item.planCode === planCode)!;
  const annualCents = catalog?.find((plan) => plan.planCode === planCode)?.annualCents ?? null;
  const annualChosen = annual && typeof annualCents === "number" && annualCents > 0;
  // O anual é um PIX único: cartão só na mensalidade.
  const cardChosen = cardEnabled && !annualChosen && paymentMethod === "CREDIT_CARD";
  const submitLabel = singleScreen
    ? cardChosen
      ? "Pagar com cartão"
      : "Pagar com PIX"
    : "Continuar com este plano";
  const money = (cents: number) => `R$ ${(cents / 100).toFixed(2).replace(".", ",")}`;
  const setPlan = (next: PatientPlanCode) => {
    setPlanCode(next);
    const slots = PATIENT_PLAN_OPTIONS.find((item) => item.planCode === next)!.dependentSlots;
    setCpfs((current) => current.slice(0, slots));
    setPhones((current) => current.slice(0, slots));
    setError(null);
  };
  const submit = async () => {
    if (
      submittingRef.current ||
      disabled ||
      submitting ||
      (availablePlans && !availablePlans.includes(planCode))
    )
      return;
    submittingRef.current = true;
    setOwnSubmitting(true);
    try {
      setError(null);
      let selection: ReturnType<typeof normalizePatientPlanSelection>;
      try {
        selection = normalizePatientPlanSelection(
          planCode,
          cpfs,
          holderCpf,
          option.company ? { cnpj, name: companyName } : undefined,
          phones,
        );
      } catch (invalid) {
        // The validation says exactly what to fix ("CNPJ inválido.",
        // "Dependentes duplicados."); show it instead of a generic message.
        setError(
          invalid instanceof Error && invalid.message
            ? `${invalid.message} Corrija e toque em “${submitLabel}”.`
            : "Não foi possível validar a seleção. Confira os dados e tente novamente.",
        );
        return;
      }
      await onSubmit({
        planCode: selection.planCode,
        dependentCpfs: [...selection.dependentCpfs],
        dependentPhones: [...selection.dependentPhones],
        ...(selection.company ? { company: selection.company } : {}),
        ...(annualChosen ? { annualTotalCents: annualCents } : {}),
        ...(cardChosen ? { paymentMethod: "CREDIT_CARD" as const } : {}),
      });
      forgetChosenPatientPlan();
    } catch {
      setError("Não foi possível validar a seleção. Confira os dados e tente novamente.");
    } finally {
      submittingRef.current = false;
      setOwnSubmitting(false);
    }
  };
  const busy = disabled || submitting || ownSubmitting;
  return (
    <section className="patient-plan-selector" aria-labelledby="patient-plan-title">
      <h2 id="patient-plan-title">{singleScreen ? "Contrate em uma tela" : "Escolha seu plano"}</h2>
      {singleScreen ? (
        <p className="patient-muted">
          Três passos nesta mesma tela: escolha o plano, confira os dados e pague.
        </p>
      ) : null}
      {chosen ? (
        <p className="patient-muted">
          Já marcamos o plano que você escolheu na página de planos. Você pode trocar antes de
          continuar.
        </p>
      ) : null}
      <fieldset className="patient-plan-fieldset" disabled={busy}>
        <legend className="patient-plan-legend">{singleScreen ? "1. Plano" : "Plano"}</legend>
        {PATIENT_PLAN_OPTIONS.filter(
          // Empresa and Familiar + pessoa adicional appear only when the server offers them.
          (item) => (!item.company && !item.familyExtra) || availablePlans?.includes(item.planCode),
        ).map((item) => (
          // One option per row: the radio, the name with price, and what it covers.
          <label
            key={item.planCode}
            className="patient-plan-option"
            data-selected={planCode === item.planCode ? "true" : undefined}
          >
            <input
              type="radio"
              name="patient-plan"
              checked={planCode === item.planCode}
              disabled={availablePlans !== undefined && !availablePlans.includes(item.planCode)}
              onChange={() => setPlan(item.planCode)}
            />
            <span className="patient-plan-option-text">
              <span className="patient-plan-option-name">
                {item.name} — R$ {(amountOf(item) / 100).toFixed(2).replace(".", ",")}/mês
              </span>
              <small className="patient-plan-option-detail">
                {/* Empresa na tabela nova (flag eva.proposta_empresa_preco_faixa): o preço não é mais por vida. */}
                {item.company && amountOf(item) !== item.amountCents
                  ? "Plano empresa no CNPJ"
                  : item.label}
              </small>
            </span>
          </label>
        ))}
      </fieldset>
      <p className="patient-muted">
        Sem taxa de adesão. Plano mensal, pago antes por {cardEnabled ? "PIX ou cartão" : "PIX"},
        com fidelidade de 12 meses. Se cancelar antes do fim, há multa de 30% sobre a mensalidade
        dos meses restantes. Pessoa física pode desistir em até 7 dias da ativação, sem multa e com
        devolução do valor pago.
      </p>
      {typeof annualCents === "number" && annualCents > 0 ? (
        <label className="patient-plan-option" data-selected={annualChosen ? "true" : undefined}>
          <input
            type="checkbox"
            checked={annual}
            disabled={busy}
            onChange={(event) => setAnnual(event.target.checked)}
          />
          <span className="patient-plan-option-text">
            <span className="patient-plan-option-name">
              Anual — pague 12 meses à vista com 20% de desconto: {money(annualCents)}
            </span>
            <small className="patient-plan-option-detail">
              Você economiza {money(amountOf(option) * 12 - annualCents)} em relação a 12
              mensalidades. Um PIX só; a renovação depois do ano é opcional.
            </small>
          </span>
        </label>
      ) : null}
      {option.company ? (
        <fieldset className="patient-plan-fieldset" disabled={busy}>
          <legend className="patient-plan-legend">
            {singleScreen ? "2. Dados da empresa" : "Dados da empresa"}
          </legend>
          <p>Você entra como a primeira vida. A cobrança sai no CNPJ.</p>
          <label className="patient-plan-field" htmlFor="company-cnpj">
            CNPJ
            <input
              id="company-cnpj"
              inputMode="numeric"
              autoComplete="off"
              value={cnpj}
              onChange={(event) => setCnpj(event.target.value.replace(/\D/g, "").slice(0, 14))}
            />
          </label>
          <label className="patient-plan-field" htmlFor="company-name">
            Razão social
            <input
              id="company-name"
              autoComplete="organization"
              maxLength={180}
              value={companyName}
              onChange={(event) => setCompanyName(event.target.value)}
            />
          </label>
        </fieldset>
      ) : null}
      {option.dependentSlots > 0 ? (
        <fieldset className="patient-plan-fieldset" disabled={busy}>
          <legend className="patient-plan-legend">
            {singleScreen && !option.company ? "2. " : ""}
            {option.company ? "Funcionários" : "Dependentes"}
          </legend>
          <p className="patient-muted">
            {option.company
              ? "Para cada funcionário, informe o CPF e o celular."
              : "Para incluir um dependente, informe o CPF e o celular dele. Se for menor sem celular, use o seu."}
          </p>
          {Array.from({ length: option.dependentSlots }, (_, index) => {
            const who = option.company
              ? `funcionário ${index + 1}`
              : option.familyExtra && index >= 2
                ? `pessoa adicional ${index - 1}`
                : `dependente ${index + 1}`;
            const article = !option.company && option.familyExtra && index >= 2 ? "da" : "do";
            // CPF and phone go together: once one is typed the other is required too.
            const required =
              Boolean(option.company) ||
              Boolean(cpfs[index]) ||
              patientPhoneDigits(phones[index] ?? "").length > 0;
            return (
              <div key={index} className="patient-plan-dependent">
                <label className="patient-plan-field" htmlFor={`dependent-cpf-${index + 1}`}>
                  {`CPF ${article} ${who}`}
                  <input
                    id={`dependent-cpf-${index + 1}`}
                    inputMode="numeric"
                    autoComplete="off"
                    placeholder="000.000.000-00"
                    required={required}
                    aria-required={required}
                    value={formatCpf(cpfs[index] ?? "")}
                    onChange={(event) =>
                      setCpfs((current) => {
                        const next = [...current];
                        next[index] = cpfDigits(event.target.value);
                        return next;
                      })
                    }
                  />
                </label>
                <label className="patient-plan-field" htmlFor={`dependent-phone-${index + 1}`}>
                  {`Celular ${article} ${who}`}
                  <input
                    id={`dependent-phone-${index + 1}`}
                    type="tel"
                    inputMode="tel"
                    autoComplete="off"
                    placeholder="(00) 90000-0000"
                    required={required}
                    aria-required={required}
                    value={formatPatientPhone(phones[index] ?? "")}
                    onChange={(event) =>
                      setPhones((current) => {
                        const next = [...current];
                        next[index] = patientPhoneDigits(event.target.value);
                        return next;
                      })
                    }
                  />
                </label>
              </div>
            );
          })}
        </fieldset>
      ) : null}
      {singleScreen && !option.company && option.dependentSlots === 0 ? (
        <fieldset className="patient-plan-fieldset" disabled={busy}>
          <legend className="patient-plan-legend">2. Seus dados</legend>
          <p className="patient-muted">
            Usamos o nome, o CPF e o celular do seu cadastro. Para mudar algum dado, fale com a
            equipe antes de pagar.
          </p>
        </fieldset>
      ) : null}
      {cardEnabled && !annualChosen ? (
        <fieldset className="patient-plan-fieldset" disabled={busy}>
          <legend className="patient-plan-legend">
            {singleScreen ? "3. Pagamento" : "Forma de pagamento"}
          </legend>
          <label
            className="patient-plan-option"
            data-selected={paymentMethod === "PIX" ? "true" : undefined}
          >
            <input
              type="radio"
              name="patient-payment-method"
              checked={paymentMethod === "PIX"}
              onChange={() => setPaymentMethod("PIX")}
            />
            <span className="patient-plan-option-text">
              <span className="patient-plan-option-name">PIX</span>
              <small className="patient-plan-option-detail">
                Você recebe o QR Code e o código para copiar. Todo mês chega um PIX novo.
              </small>
            </span>
          </label>
          <label
            className="patient-plan-option"
            data-selected={paymentMethod === "CREDIT_CARD" ? "true" : undefined}
          >
            <input
              type="radio"
              name="patient-payment-method"
              checked={paymentMethod === "CREDIT_CARD"}
              onChange={() => setPaymentMethod("CREDIT_CARD")}
            />
            <span className="patient-plan-option-text">
              <span className="patient-plan-option-name">Cartão de crédito</span>
              <small className="patient-plan-option-detail">
                Você informa o cartão na página segura do Asaas, não aqui. As próximas mensalidades
                são cobradas no mesmo cartão.
              </small>
            </span>
          </label>
        </fieldset>
      ) : singleScreen ? (
        <fieldset className="patient-plan-fieldset" disabled={busy}>
          <legend className="patient-plan-legend">3. Pagamento</legend>
          <p className="patient-muted">Pagamento por PIX: o QR Code aparece logo abaixo.</p>
        </fieldset>
      ) : null}
      {error ? <p role="alert">{error}</p> : null}
      <button
        type="button"
        className="patient-button"
        disabled={busy || (availablePlans !== undefined && !availablePlans.includes(planCode))}
        onClick={() => void submit()}
      >
        {submitting || ownSubmitting ? "Salvando…" : submitLabel}
      </button>
    </section>
  );
}
