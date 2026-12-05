import { useQueryClient } from "@tanstack/react-query";
import { ArrowLeft, UserPlus } from "lucide-react";
import { useState, type FormEvent } from "react";
import { Link, useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { Button, Card, Field } from "../ui";
import { useTenantRuntime } from "../../config/TenantRuntime";
import { rememberDemoCounterparty } from "../../data/portfolio-data";
import { invokeAssetOperation } from "../../lib/asset-operations";
import {
  BRAZILIAN_STATES,
  buildCounterpartyPayload,
  emptyCounterpartyDraft,
  validateCounterpartyDraft,
  type CounterpartyDraft,
  type CounterpartyErrors,
} from "../../lib/counterparty-form";
import { env } from "../../lib/env";

/**
 * Cadastro de cliente PF ou PJ (contraparte) usado por vendas e locações de
 * veículos. Grava pela ação `upsert-counterparty` da `asset-operations`.
 */
export function CounterpartyForm({ showDriverLicense = true }: { showDriverLicense?: boolean }) {
  const { tenant } = useTenantRuntime();
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [draft, setDraft] = useState<CounterpartyDraft>(emptyCounterpartyDraft);
  const [errors, setErrors] = useState<CounterpartyErrors>({});
  const [submitting, setSubmitting] = useState(false);
  const person = draft.personType === "PERSON";

  function update<K extends keyof CounterpartyDraft>(field: K, value: CounterpartyDraft[K]) {
    setDraft((current) => ({ ...current, [field]: value }));
    setErrors((current) => ({ ...current, [field]: undefined }));
  }

  function input(field: keyof CounterpartyDraft) {
    return {
      name: field,
      value: draft[field],
      "aria-invalid": Boolean(errors[field]),
      onChange: (event: { target: { value: string } }) => update(field, event.target.value),
    };
  }

  async function handleSubmit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const found = validateCounterpartyDraft(draft);
    if (Object.keys(found).length) {
      setErrors(found);
      toast.error("Revise os campos destacados antes de salvar.");
      return;
    }
    setSubmitting(true);
    try {
      const payload = buildCounterpartyPayload(draft);
      await invokeAssetOperation("upsert-counterparty", tenant.slug, payload);
      if (env.useMocks) {
        rememberDemoCounterparty({
          displayName: payload.displayName,
          identifier: payload.identifier,
          billingPhone: payload.billingPhone,
          relationship: "Sem contrato ativo",
        });
      }
      await queryClient.invalidateQueries({ queryKey: ["portfolio-customers"] });
      await queryClient.invalidateQueries({ queryKey: ["asset-customers"] });
      toast.success(
        env.useMocks
          ? "Cliente cadastrado no modo demonstrativo."
          : "Cliente cadastrado com sucesso.",
      );
      navigate("/clientes");
    } catch (error) {
      toast.error(error instanceof Error ? error.message : "Não foi possível salvar o cliente.");
    } finally {
      setSubmitting(false);
    }
  }

  return (
    <div className="page-stack">
      <div className="page-back-link">
        <Link to="/clientes">
          <ArrowLeft size={16} /> Voltar para clientes
        </Link>
      </div>
      <Card
        title="Novo cliente"
        description="Comprador, locatário ou motorista, pessoa física ou empresa. Os dados de cobrança ficam protegidos e aparecem mascarados nas listas."
        action={<UserPlus size={22} aria-hidden="true" />}
      >
        <form
          className="customer-create-form"
          onSubmit={(event) => void handleSubmit(event)}
          noValidate
        >
          <section className="form-section compact-form-section">
            <div className="section-heading">
              <div>
                <h2>Identificação</h2>
                <p className="muted">CPF para pessoa física, CNPJ para empresa.</p>
              </div>
            </div>
            <div className="form-grid">
              <Field label="Tipo de cliente">
                <select
                  name="personType"
                  value={draft.personType}
                  onChange={(event) => {
                    update("personType", event.target.value as CounterpartyDraft["personType"]);
                    setErrors({});
                  }}
                >
                  <option value="PERSON">Pessoa física</option>
                  <option value="LEGAL_ENTITY">Pessoa jurídica</option>
                </select>
              </Field>
              <Field label={person ? "Nome completo" : "Razão social"} error={errors.displayName}>
                <input {...input("displayName")} autoComplete={person ? "name" : "organization"} />
              </Field>
              <Field label={person ? "CPF" : "CNPJ"} error={errors.identifier}>
                <input
                  {...input("identifier")}
                  inputMode={person ? "numeric" : "text"}
                  autoComplete="off"
                />
              </Field>
              {!person && (
                <Field label="Nome fantasia (opcional)" error={errors.tradeName}>
                  <input {...input("tradeName")} />
                </Field>
              )}
              <Field
                label="WhatsApp de cobrança"
                hint="Com DDD. Informe o WhatsApp ou o e-mail."
                error={errors.billingPhone}
              >
                <input {...input("billingPhone")} type="tel" inputMode="tel" autoComplete="tel" />
              </Field>
              <Field label="E-mail de cobrança" error={errors.billingEmail}>
                <input {...input("billingEmail")} type="email" autoComplete="email" />
              </Field>
              <Field label="Código externo (opcional)" error={errors.externalReference}>
                <input {...input("externalReference")} />
              </Field>
            </div>
          </section>

          <section className="form-section compact-form-section">
            <div className="section-heading">
              <div>
                <h2>Endereço</h2>
                <p className="muted">Usado no contrato de venda ou de locação.</p>
              </div>
            </div>
            <div className="form-grid">
              <Field label="CEP" error={errors.postalCode}>
                <input
                  {...input("postalCode")}
                  inputMode="numeric"
                  autoComplete="postal-code"
                  maxLength={9}
                />
              </Field>
              <Field label="Logradouro" error={errors.street}>
                <input {...input("street")} autoComplete="address-line1" />
              </Field>
              <Field label="Número" error={errors.number}>
                <input {...input("number")} />
              </Field>
              <Field label="Complemento" error={errors.complement}>
                <input {...input("complement")} autoComplete="address-line2" />
              </Field>
              <Field label="Bairro" error={errors.district}>
                <input {...input("district")} />
              </Field>
              <Field label="Cidade" error={errors.city}>
                <input {...input("city")} autoComplete="address-level2" />
              </Field>
              <Field label="UF" error={errors.state}>
                <select {...input("state")}>
                  <option value="">Selecione</option>
                  {BRAZILIAN_STATES.map((state) => (
                    <option key={state} value={state}>
                      {state}
                    </option>
                  ))}
                </select>
              </Field>
            </div>
          </section>

          {person && showDriverLicense && (
            <section className="form-section compact-form-section">
              <div className="section-heading">
                <div>
                  <h2>Motorista</h2>
                  <p className="muted">
                    Preencha quando o cliente for alugar um veículo para dirigir por aplicativo.
                  </p>
                </div>
              </div>
              <div className="form-grid">
                <Field label="Número da CNH" hint="11 dígitos." error={errors.driverLicenseNumber}>
                  <input {...input("driverLicenseNumber")} inputMode="numeric" maxLength={11} />
                </Field>
              </div>
            </section>
          )}

          <div className="card-actions">
            <Link className="button button-secondary" to="/clientes">
              Cancelar
            </Link>
            <Button type="submit" disabled={submitting}>
              {submitting ? "Salvando…" : "Cadastrar cliente"}
            </Button>
          </div>
        </form>
      </Card>
    </div>
  );
}
