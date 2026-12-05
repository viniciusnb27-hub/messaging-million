import { useMemo, useState, type FormEvent } from "react";
import { Badge, Button, Card, EmptyState, Field, Skeleton } from "../../components/ui";
import { isValidCnpj, isValidCpf } from "../../lib/counterparty-form";
import {
  useJuridicoContext,
  useJuridicoMutation,
  useLegalClients,
  useLegalDocuments,
  useLegalMatters,
  juridicoRepository,
  type LegalMatter,
  type NewClientInput,
  type NewMatterInput,
} from "./juridico-data";
import {
  DOCUMENT_CATEGORY_LABELS,
  MATTER_STATUS_LABELS,
  PRACTICE_AREA_LABELS,
  safeDocumentFileName,
  validateDocumentFile,
  type LegalDocumentCategory,
  type LegalPracticeArea,
} from "./juridico-rules";

const emptyClient: NewClientInput = {
  clientType: "PF",
  displayName: "",
  identifier: "",
  billingEmail: "",
  billingPhone: "",
};

export function validateNewClient(input: NewClientInput): string | null {
  if (input.displayName.trim().length < 3) {
    return input.clientType === "PF" ? "Informe o nome completo." : "Informe a razão social.";
  }
  const valid =
    input.clientType === "PF" ? isValidCpf(input.identifier) : isValidCnpj(input.identifier);
  if (!valid) return input.clientType === "PF" ? "CPF inválido." : "CNPJ inválido.";
  if (!input.billingEmail.trim() && !input.billingPhone.replace(/\D/g, "")) {
    return "Informe e-mail ou telefone para cobrança.";
  }
  return null;
}

function NewClientForm({
  tenantSlug,
  organizationId,
}: {
  tenantSlug: string;
  organizationId: string;
}) {
  const [draft, setDraft] = useState<NewClientInput>(emptyClient);
  const [error, setError] = useState<string | null>(null);
  const create = useJuridicoMutation((repository, input: NewClientInput) =>
    repository.createClient(tenantSlug, organizationId, input),
  );

  function update<K extends keyof NewClientInput>(key: K, value: NewClientInput[K]) {
    setDraft((current) => ({ ...current, [key]: value }));
  }

  function submit(event: FormEvent) {
    event.preventDefault();
    const problem = validateNewClient(draft);
    setError(problem);
    if (problem) return;
    create.mutate(draft, {
      onSuccess: () => setDraft(emptyClient),
      onError: (failure) => setError(failure.message),
    });
  }

  const person = draft.clientType === "PF";
  return (
    <form onSubmit={submit} aria-label="Novo cliente">
      <div className="form-grid">
        <Field label="Tipo">
          <select
            name="clientType"
            value={draft.clientType}
            onChange={(event) => update("clientType", event.target.value as "PF" | "PJ")}
          >
            <option value="PF">Pessoa física</option>
            <option value="PJ">Pessoa jurídica</option>
          </select>
        </Field>
        <Field label={person ? "Nome completo" : "Razão social"}>
          <input
            name="displayName"
            value={draft.displayName}
            onChange={(event) => update("displayName", event.target.value)}
            autoComplete="off"
          />
        </Field>
        <Field label={person ? "CPF" : "CNPJ"} hint="Guardado cifrado; a tela mostra só o final.">
          <input
            name="identifier"
            value={draft.identifier}
            onChange={(event) => update("identifier", event.target.value)}
            inputMode="numeric"
            autoComplete="off"
          />
        </Field>
        <Field label="E-mail para cobrança">
          <input
            name="billingEmail"
            type="email"
            value={draft.billingEmail}
            onChange={(event) => update("billingEmail", event.target.value)}
            autoComplete="off"
          />
        </Field>
        <Field label="Telefone para cobrança">
          <input
            name="billingPhone"
            value={draft.billingPhone}
            onChange={(event) => update("billingPhone", event.target.value)}
            inputMode="tel"
            autoComplete="off"
          />
        </Field>
      </div>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      <div className="card-actions">
        <Button type="submit" disabled={create.isPending}>
          {create.isPending ? "Salvando…" : "Cadastrar cliente"}
        </Button>
      </div>
    </form>
  );
}

function NewMatterForm({ organizationId, clientId }: { organizationId: string; clientId: string }) {
  const [title, setTitle] = useState("");
  const [practiceArea, setPracticeArea] = useState<LegalPracticeArea>("CIVEL");
  const [error, setError] = useState<string | null>(null);
  const create = useJuridicoMutation((repository, input: NewMatterInput) =>
    repository.createMatter(organizationId, input),
  );

  function submit(event: FormEvent) {
    event.preventDefault();
    if (title.trim().length < 3) {
      setError("Descreva o caso em poucas palavras.");
      return;
    }
    setError(null);
    create.mutate(
      { clientId, title: title.trim(), practiceArea },
      { onSuccess: () => setTitle(""), onError: (failure) => setError(failure.message) },
    );
  }

  return (
    <form onSubmit={submit} aria-label="Novo caso">
      <div className="form-grid">
        <Field label="Caso ou assunto">
          <input
            name="matterTitle"
            value={title}
            onChange={(event) => setTitle(event.target.value)}
            autoComplete="off"
          />
        </Field>
        <Field label="Área">
          <select
            name="practiceArea"
            value={practiceArea}
            onChange={(event) => setPracticeArea(event.target.value as LegalPracticeArea)}
          >
            {Object.entries(PRACTICE_AREA_LABELS).map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </Field>
      </div>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
      <div className="card-actions">
        <Button type="submit" variant="secondary" disabled={create.isPending}>
          Abrir caso
        </Button>
      </div>
    </form>
  );
}

function MatterDocuments({
  organizationId,
  matter,
}: {
  organizationId: string;
  matter: LegalMatter;
}) {
  const documents = useLegalDocuments(organizationId, matter.id);
  const [category, setCategory] = useState<LegalDocumentCategory>("OUTRO");
  const [error, setError] = useState<string | null>(null);
  const upload = useJuridicoMutation((repository, file: File) => {
    const fileName = safeDocumentFileName(file.name);
    if (!fileName) throw new Error("Envie PDF, JPG, PNG ou DOCX.");
    return repository.uploadDocument(organizationId, matter.id, file, fileName, category);
  });

  function pick(file: File | undefined) {
    if (!file) return;
    const problem = validateDocumentFile(file);
    setError(problem);
    if (problem) return;
    upload.mutate(file, { onError: (failure) => setError(failure.message) });
  }

  async function open(objectPath: string) {
    try {
      const url = await juridicoRepository().documentUrl(objectPath);
      window.open(url, "_blank", "noopener,noreferrer");
    } catch (failure) {
      setError(failure instanceof Error ? failure.message : "Não foi possível abrir o documento.");
    }
  }

  return (
    <div className="page-stack">
      <h4>Documentos do caso {matter.number}</h4>
      {documents.isLoading ? (
        <Skeleton />
      ) : documents.isError ? (
        <p role="alert">Você não tem acesso aos documentos deste caso.</p>
      ) : (documents.data ?? []).length === 0 ? (
        <EmptyState title="Nenhum documento" description="Envie procuração, contrato ou provas." />
      ) : (
        <ul>
          {(documents.data ?? []).map((document) => (
            <li key={document.id}>
              <button
                type="button"
                className="text-link"
                onClick={() => void open(document.objectPath)}
              >
                {document.fileName}
              </button>{" "}
              <Badge>{DOCUMENT_CATEGORY_LABELS[document.category]}</Badge>
            </li>
          ))}
        </ul>
      )}
      <div className="form-grid">
        <Field label="Tipo do documento">
          <select
            name="documentCategory"
            value={category}
            onChange={(event) => setCategory(event.target.value as LegalDocumentCategory)}
          >
            {Object.entries(DOCUMENT_CATEGORY_LABELS).map(([value, label]) => (
              <option key={value} value={value}>
                {label}
              </option>
            ))}
          </select>
        </Field>
        <Field
          label="Arquivo"
          hint="PDF, JPG, PNG ou DOCX, até 20 MB. Acesso só de sócio e advogado."
        >
          <input
            name="documentFile"
            type="file"
            accept=".pdf,.jpg,.jpeg,.png,.docx"
            onChange={(event) => pick(event.target.files?.[0])}
            disabled={upload.isPending}
          />
        </Field>
      </div>
      {error && (
        <p className="field-error" role="alert">
          {error}
        </p>
      )}
    </div>
  );
}

export function JuridicoClientesPage() {
  const { tenantSlug, organizationId, organization } = useJuridicoContext();
  const clients = useLegalClients(organizationId);
  const matters = useLegalMatters(organizationId);
  const [selectedClientId, setSelectedClientId] = useState<string | null>(null);
  const [selectedMatterId, setSelectedMatterId] = useState<string | null>(null);

  const clientMatters = useMemo(
    () => (matters.data ?? []).filter((matter) => matter.clientId === selectedClientId),
    [matters.data, selectedClientId],
  );
  const selectedClient = (clients.data ?? []).find((client) => client.id === selectedClientId);
  const selectedMatter = clientMatters.find((matter) => matter.id === selectedMatterId) ?? null;

  if (organization.isError) {
    return (
      <div className="page-stack" role="alert">
        Não foi possível identificar o escritório.
      </div>
    );
  }

  return (
    <div className="page-stack">
      <Card
        title="Clientes do escritório"
        description="Pessoas e empresas atendidas. Dados sigilosos: cada escritório vê só os próprios."
      >
        {clients.isLoading || !organizationId ? (
          <Skeleton />
        ) : clients.isError ? (
          <p role="alert">Não foi possível carregar os clientes.</p>
        ) : (clients.data ?? []).length === 0 ? (
          <EmptyState title="Nenhum cliente" description="Cadastre o primeiro cliente abaixo." />
        ) : (
          <table className="data-table">
            <thead>
              <tr>
                <th>Cliente</th>
                <th>Tipo</th>
                <th>Documento</th>
                <th>Casos</th>
              </tr>
            </thead>
            <tbody>
              {(clients.data ?? []).map((client) => (
                <tr key={client.id} aria-selected={client.id === selectedClientId}>
                  <td>
                    <button
                      type="button"
                      className="text-link"
                      onClick={() => {
                        setSelectedClientId(client.id);
                        setSelectedMatterId(null);
                      }}
                    >
                      {client.displayName}
                    </button>
                  </td>
                  <td>{client.clientType === "PF" ? "Pessoa física" : "Pessoa jurídica"}</td>
                  <td>{client.identifierLast4 ? `final ${client.identifierLast4}` : "—"}</td>
                  <td>
                    {(matters.data ?? []).filter((matter) => matter.clientId === client.id).length}
                  </td>
                </tr>
              ))}
            </tbody>
          </table>
        )}
        {organizationId && (
          <NewClientForm tenantSlug={tenantSlug} organizationId={organizationId} />
        )}
      </Card>

      {selectedClient && organizationId && (
        <Card title={`Casos de ${selectedClient.displayName}`}>
          {clientMatters.length === 0 ? (
            <EmptyState title="Nenhum caso" description="Abra o primeiro caso deste cliente." />
          ) : (
            <table className="data-table">
              <thead>
                <tr>
                  <th>Número</th>
                  <th>Caso</th>
                  <th>Área</th>
                  <th>Situação</th>
                </tr>
              </thead>
              <tbody>
                {clientMatters.map((matter) => (
                  <tr key={matter.id}>
                    <td>{matter.number}</td>
                    <td>
                      <button
                        type="button"
                        className="text-link"
                        onClick={() => setSelectedMatterId(matter.id)}
                      >
                        {matter.title}
                      </button>
                    </td>
                    <td>{PRACTICE_AREA_LABELS[matter.practiceArea]}</td>
                    <td>
                      <Badge tone={matter.status === "OPEN" ? "info" : "neutral"}>
                        {MATTER_STATUS_LABELS[matter.status]}
                      </Badge>
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          )}
          <NewMatterForm organizationId={organizationId} clientId={selectedClient.id} />
          {selectedMatter && (
            <MatterDocuments organizationId={organizationId} matter={selectedMatter} />
          )}
        </Card>
      )}
    </div>
  );
}
