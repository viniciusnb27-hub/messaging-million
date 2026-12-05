import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { CheckCircle2, Rocket } from "lucide-react";
import { useEffect, useState, type FormEvent } from "react";
import { useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { QueryError, QueryLoading } from "../components/QueryState";
import { Button, Card, Field } from "../components/ui";
import {
  fetchVerticalTemplates,
  provisionTenant,
  slugify,
  validateProvisionForm,
  verticalLabels,
  type ProvisionForm,
  type Vertical,
} from "../lib/platform-provisioning";

const emptyForm: ProvisionForm = {
  vertical: "patrimonio",
  slug: "",
  displayName: "",
  legalName: "",
  taxId: "",
  brandName: "",
  logoUrl: "",
  primaryColor: "#101A2E",
  secondaryColor: "#3156D3",
  supportEmail: "",
  supportWhatsapp: "",
  modules: [],
  hostname: "",
  ownerEmail: "",
  reason: "",
};

export function TenantFactoryPage() {
  const navigate = useNavigate();
  const queryClient = useQueryClient();
  const [form, setForm] = useState<ProvisionForm>(emptyForm);
  const [slugTouched, setSlugTouched] = useState(false);
  const [submitted, setSubmitted] = useState(false);
  const templates = useQuery({
    queryKey: ["platform-vertical-templates"],
    queryFn: fetchVerticalTemplates,
  });
  const template = templates.data?.[form.vertical];

  // Ao trocar de vertical, começa com todos os módulos do template.
  useEffect(() => {
    if (template) setForm((current) => ({ ...current, modules: [...template.modules] }));
  }, [template]);

  const errors = validateProvisionForm(form);
  const shownErrors = submitted ? errors : {};

  const mutation = useMutation({
    mutationFn: () => provisionTenant(form),
    onSuccess: (result) => {
      toast.success(`Cliente ${result.tenantSlug} criado desligado. Ligue quando estiver pronto.`);
      void queryClient.invalidateQueries({ queryKey: ["platform-tenants"] });
      navigate("/yatta");
    },
    onError: (error: Error) => toast.error(error.message),
  });

  const set = <K extends keyof ProvisionForm>(key: K, value: ProvisionForm[K]) =>
    setForm((current) => ({ ...current, [key]: value }));

  const toggleModule = (code: string) =>
    set(
      "modules",
      form.modules.includes(code)
        ? form.modules.filter((item) => item !== code)
        : [...form.modules, code],
    );

  const submit = (event: FormEvent) => {
    event.preventDefault();
    setSubmitted(true);
    if (Object.keys(errors).length > 0) {
      toast.error("Revise os campos destacados.");
      return;
    }
    mutation.mutate();
  };

  if (templates.isLoading) return <QueryLoading label="Carregando verticais…" />;
  if (templates.error) return <QueryError error={templates.error} />;

  return (
    <form className="page-stack" onSubmit={submit}>
      <Card
        title="Novo cliente"
        description="O cliente nasce desligado: nada fica no ar até você ligar."
      >
        <div className="form-grid">
          <Field label="Vertical">
            <select
              value={form.vertical}
              onChange={(event) => set("vertical", event.target.value as Vertical)}
            >
              {(Object.keys(verticalLabels) as Vertical[])
                .filter((vertical) => templates.data?.[vertical])
                .map((vertical) => (
                  <option key={vertical} value={vertical}>
                    {templates.data?.[vertical]?.label ?? verticalLabels[vertical]}
                  </option>
                ))}
            </select>
          </Field>
          <Field label="Nome do cliente" error={shownErrors.displayName}>
            <input
              value={form.displayName}
              onChange={(event) => {
                set("displayName", event.target.value);
                if (!slugTouched) set("slug", slugify(event.target.value));
              }}
              placeholder="Empresa Exemplo"
            />
          </Field>
          <Field
            label="Identificador"
            hint="Usado no endereço e no suporte."
            error={shownErrors.slug}
          >
            <input
              value={form.slug}
              onChange={(event) => {
                setSlugTouched(true);
                set("slug", event.target.value);
              }}
              placeholder="empresa-exemplo"
            />
          </Field>
        </div>
      </Card>

      <Card title="Dados legais">
        <div className="form-grid">
          <Field label="Razão social" error={shownErrors.legalName}>
            <input
              value={form.legalName}
              onChange={(event) => set("legalName", event.target.value)}
            />
          </Field>
          <Field
            label="CNPJ ou CPF"
            hint="Guardamos só os 4 últimos dígitos."
            error={shownErrors.taxId}
          >
            <input value={form.taxId} onChange={(event) => set("taxId", event.target.value)} />
          </Field>
        </div>
      </Card>

      <Card title="Marca e suporte">
        <div className="form-grid">
          <Field label="Nome do produto" hint="Em branco: nome do cliente.">
            <input
              value={form.brandName}
              onChange={(event) => set("brandName", event.target.value)}
            />
          </Field>
          <Field label="Logo (https)" error={shownErrors.logoUrl}>
            <input value={form.logoUrl} onChange={(event) => set("logoUrl", event.target.value)} />
          </Field>
          <Field label="Cor principal" error={shownErrors.primaryColor}>
            <input
              type="color"
              value={form.primaryColor}
              onChange={(event) => set("primaryColor", event.target.value)}
            />
          </Field>
          <Field label="Cor secundária" error={shownErrors.secondaryColor}>
            <input
              type="color"
              value={form.secondaryColor}
              onChange={(event) => set("secondaryColor", event.target.value)}
            />
          </Field>
          <Field label="E-mail de suporte" error={shownErrors.supportEmail}>
            <input
              type="email"
              value={form.supportEmail}
              onChange={(event) => set("supportEmail", event.target.value)}
            />
          </Field>
          <Field label="WhatsApp de suporte" error={shownErrors.supportWhatsapp}>
            <input
              value={form.supportWhatsapp}
              onChange={(event) => set("supportWhatsapp", event.target.value)}
              placeholder="+55 11 99999-0000"
            />
          </Field>
        </div>
      </Card>

      <Card title="Módulos" description="Desmarque o que o cliente não contratou.">
        <div className="task-list">
          {(template?.modules ?? []).map((code) => (
            <label className="task-item" key={code}>
              <input
                type="checkbox"
                checked={form.modules.includes(code)}
                onChange={() => toggleModule(code)}
              />
              <div>
                <strong>{code.replace(/_/g, " ")}</strong>
              </div>
            </label>
          ))}
        </div>
      </Card>

      <Card title="Domínio e dono">
        <div className="form-grid">
          <Field
            label="Domínio do painel"
            hint="Pode ficar para depois."
            error={shownErrors.hostname}
          >
            <input
              value={form.hostname}
              onChange={(event) => set("hostname", event.target.value)}
              placeholder="gestao.cliente.com.br"
            />
          </Field>
          <Field
            label="E-mail do dono"
            hint="Convite OWNER válido por 7 dias."
            error={shownErrors.ownerEmail}
          >
            <input
              type="email"
              value={form.ownerEmail}
              onChange={(event) => set("ownerEmail", event.target.value)}
            />
          </Field>
          <Field label="Motivo" hint="Fica na auditoria." error={shownErrors.reason}>
            <input
              value={form.reason}
              onChange={(event) => set("reason", event.target.value)}
              placeholder="Contrato assinado"
            />
          </Field>
        </div>
        <div className="task-list">
          {[
            "Empresa e organização",
            "Marca, módulos e domínio",
            "Instância desligada no registro",
            "Convite do dono",
          ].map((label) => (
            <div className="task-item" key={label}>
              <CheckCircle2 size={17} />
              <div>
                <strong>{label}</strong>
              </div>
            </div>
          ))}
        </div>
        <div className="card-actions">
          <Button type="submit" disabled={mutation.isPending}>
            <Rocket size={16} /> Criar cliente desligado
          </Button>
        </div>
      </Card>
    </form>
  );
}
