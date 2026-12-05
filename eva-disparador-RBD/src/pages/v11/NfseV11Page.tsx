import { useEffect, useRef, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import {
  CircleAlert,
  CircleCheck,
  Clock,
  FileDown,
  FileText,
  Receipt,
  RotateCw,
  Ban,
  ShieldCheck,
} from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Textarea } from "@/components/ui/textarea";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  EmptyState,
  GlassCard,
  MetricCard,
  PageHeader,
  ResponsiveDataView,
  StatusBadge,
} from "@/components/eva";
import { V11ReadModelError, V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
import { useAuthStore } from "@/stores/authStore";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import { callEvaV11Command, callEvaV11ReadModel, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { formatDateBR, formatMoneyCents } from "@/lib/eva/v11/format";
import {
  NFSE_PROVIDER_LABEL,
  NFSE_REGIME_LABEL,
  NFSE_STATUS_LABEL,
  NFSE_STATUS_TONE,
  base64ToBlob,
  bytesToBase64,
  describeCertificate,
  formatAccessKey,
  missingSettings,
  normalizeNfseCertificateStatus,
  normalizeNfseOverview,
  settingsToPayload,
  validateCertificateUpload,
  type NfseInvoice,
  type NfseProvider,
  type NfseSettings,
} from "@/lib/eva/nfse";

const ALL = "TODAS";
const STATUS_FILTERS = [
  { value: ALL, label: "Todas" },
  { value: "PENDENTE", label: NFSE_STATUS_LABEL.PENDENTE },
  { value: "EMITIDA", label: NFSE_STATUS_LABEL.EMITIDA },
  { value: "ERRO", label: NFSE_STATUS_LABEL.ERRO },
  { value: "CANCELADA", label: NFSE_STATUS_LABEL.CANCELADA },
];

function InvoiceStatus({ invoice }: { invoice: NfseInvoice }) {
  const icon =
    invoice.status === "EMITIDA" ? (
      <CircleCheck className="size-3" aria-hidden="true" />
    ) : invoice.status === "ERRO" ? (
      <CircleAlert className="size-3" aria-hidden="true" />
    ) : invoice.status === "CANCELADA" ? (
      <Ban className="size-3" aria-hidden="true" />
    ) : (
      <Clock className="size-3" aria-hidden="true" />
    );
  return (
    <StatusBadge tone={NFSE_STATUS_TONE[invoice.status]} icon={icon}>
      {invoice.status === "EMITIDA" && invoice.cancelRequested
        ? "Cancelando"
        : NFSE_STATUS_LABEL[invoice.status]}
    </StatusBadge>
  );
}

function Field({
  id,
  label,
  hint,
  children,
}: {
  id: string;
  label: string;
  hint?: string;
  children: React.ReactNode;
}) {
  return (
    <div className="space-y-1.5">
      <Label htmlFor={id}>{label}</Label>
      {children}
      {hint ? <p className="text-xs text-muted-foreground">{hint}</p> : null}
    </div>
  );
}

function CertificateCard({ empresaId, canManage }: { empresaId: string; canManage: boolean }) {
  const queryClient = useQueryClient();
  const status = useEvaV11ReadModel<unknown>({
    name: "eva_nfse_certificate_status",
    args: { p_empresa_id: empresaId },
    staleTime: 30_000,
  });
  const view = describeCertificate(normalizeNfseCertificateStatus(status.data));
  const fileRef = useRef<HTMLInputElement>(null);
  const [password, setPassword] = useState("");
  const [fileName, setFileName] = useState("");
  const [sending, setSending] = useState(false);

  const clearSecrets = () => {
    setPassword("");
    setFileName("");
    if (fileRef.current) fileRef.current.value = "";
  };

  // Sem useMutation de propósito: o cache do react-query guardaria arquivo e senha em `variables`.
  const send = async () => {
    const file = fileRef.current?.files?.[0] ?? null;
    const problem = validateCertificateUpload(file, password);
    if (problem || !file) {
      toast.error(problem ?? "Escolha o arquivo do certificado.");
      return;
    }
    setSending(true);
    try {
      const pfxBase64 = bytesToBase64(new Uint8Array(await file.arrayBuffer()));
      await callEvaV11Command("eva_nfse_set_certificate", {
        p_empresa_id: empresaId,
        p_pfx_base64: pfxBase64,
        p_password: password,
      });
      toast.success("Certificado enviado. A validade aparece depois da primeira leitura.");
      void queryClient.invalidateQueries({
        queryKey: ["eva-v11", "eva_nfse_certificate_status"],
      });
    } catch {
      toast.error("Não foi possível guardar o certificado. Confira o arquivo e a senha.");
    } finally {
      clearSecrets();
      setSending(false);
    }
  };

  const tone =
    view.kind === "ok" ? "text-success" : view.kind === "expired" ? "text-danger" : "text-warning";

  return (
    <GlassCard className="space-y-4 p-4 sm:p-6">
      <div>
        <h2 className="flex items-center gap-2 text-lg font-semibold text-foreground">
          <ShieldCheck className="size-5" aria-hidden="true" />
          Certificado digital A1
        </h2>
        <p className="mt-1 text-sm leading-6 text-muted-foreground">
          Necessário para emitir direto na Receita. O arquivo e a senha ficam guardados em cofre no
          servidor e nunca aparecem aqui depois de enviados.
        </p>
      </div>

      <div role="status" className="text-sm">
        {status.isLoading ? (
          <p className="text-muted-foreground">Carregando...</p>
        ) : status.isError ? (
          <p className="text-warning">Não foi possível ler a situação do certificado.</p>
        ) : view.kind === "none" ? (
          <p className="text-warning">Nenhum certificado enviado.</p>
        ) : view.kind === "waiting" ? (
          <p className="text-muted-foreground">
            Certificado enviado, aguardando primeira leitura. Titular e validade aparecem depois que
            o sistema abrir o arquivo.
          </p>
        ) : (
          <div className="space-y-1">
            <p className="text-foreground">Titular: {view.subject}</p>
            <p className={tone}>
              {view.kind === "expired"
                ? `Vencido em ${formatDateBR(view.expiresAt)}. Envie um certificado novo.`
                : view.kind === "expiring"
                  ? `Vence em ${formatDateBR(view.expiresAt)} (${view.daysLeft} dias). Providencie a renovação.`
                  : `Válido até ${formatDateBR(view.expiresAt)}.`}
            </p>
          </div>
        )}
      </div>

      {canManage ? (
        <form
          className="grid gap-4 sm:grid-cols-2"
          autoComplete="off"
          onSubmit={(event) => {
            event.preventDefault();
            void send();
          }}
        >
          <Field id="nfse-cert-arquivo" label="Arquivo do certificado" hint="Formato .pfx ou .p12.">
            <Input
              id="nfse-cert-arquivo"
              ref={fileRef}
              type="file"
              accept=".pfx,.p12"
              className="min-h-11"
              onChange={(event) => setFileName(event.target.files?.[0]?.name ?? "")}
              disabled={sending}
            />
          </Field>
          <Field id="nfse-cert-senha" label="Senha do certificado">
            <Input
              id="nfse-cert-senha"
              type="password"
              className="min-h-11"
              autoComplete="new-password"
              value={password}
              onChange={(event) => setPassword(event.target.value)}
              disabled={sending}
            />
          </Field>
          <div className="sm:col-span-2">
            <Button
              type="submit"
              className="min-h-11 w-full sm:w-auto"
              disabled={sending || !fileName || !password}
            >
              {sending
                ? "Enviando..."
                : view.kind === "none"
                  ? "Enviar certificado"
                  : "Trocar certificado"}
            </Button>
          </div>
        </form>
      ) : (
        <p className="text-sm text-muted-foreground">
          Só quem gere o financeiro envia o certificado.
        </p>
      )}
    </GlassCard>
  );
}

export default function NfseV11Page() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const queryClient = useQueryClient();
  const [filter, setFilter] = useState(ALL);
  const status = filter === ALL ? null : filter;
  const overviewArgs = { p_empresa_id: empresaId, p_status: status, p_limit: 100 };
  const overview = useEvaV11ReadModel<unknown>({
    name: "eva_nfse_overview",
    args: overviewArgs,
    enabled: Boolean(empresaId),
    refetchInterval: 30_000,
  });
  const data = normalizeNfseOverview(overview.data);
  const [form, setForm] = useState<NfseSettings>(data.settings);
  const [formLoaded, setFormLoaded] = useState(false);

  useEffect(() => {
    if (overview.data && !formLoaded) {
      setForm(normalizeNfseOverview(overview.data).settings);
      setFormLoaded(true);
    }
  }, [overview.data, formLoaded]);

  const refresh = () =>
    queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_nfse_overview"] });

  const save = useMutation({
    mutationFn: () =>
      callEvaV11Command("eva_nfse_settings_save", {
        p_empresa_id: empresaId,
        p_settings: settingsToPayload(form),
      }),
    onSuccess: () => {
      toast.success("Configuração fiscal salva.");
      void refresh();
    },
    onError: () =>
      toast.error(
        "Não foi possível salvar. Confira os campos (CNPJ com 14 números, CNAE com 7) e tente de novo.",
      ),
  });

  const reissue = useMutation({
    mutationFn: (invoiceId: string) =>
      callEvaV11Command("eva_nfse_retry", { p_empresa_id: empresaId, p_invoice_id: invoiceId }),
    onSuccess: () => {
      toast.success("Nota recolocada na fila. Ela será emitida na próxima rodada.");
      void refresh();
    },
    onError: () => toast.error("Não foi possível reemitir esta nota agora."),
  });

  const fetchFile = useMutation({
    mutationFn: async (input: { invoiceId: string; kind: "pdf" | "xml" }) => {
      const result = (await callEvaV11ReadModel<unknown>("eva_nfse_file_get", {
        p_empresa_id: empresaId,
        p_invoice_id: input.invoiceId,
        p_kind: input.kind,
      })) as { contentBase64?: string; fileName?: string } | null;
      if (!result?.contentBase64) throw new Error("arquivo_indisponivel");
      const mime = input.kind === "pdf" ? "application/pdf" : "application/xml";
      const url = URL.createObjectURL(base64ToBlob(result.contentBase64, mime));
      const anchor = document.createElement("a");
      anchor.href = url;
      anchor.download = result.fileName ?? `nota-fiscal.${input.kind}`;
      anchor.click();
      URL.revokeObjectURL(url);
    },
    onError: () => toast.error("O arquivo desta nota ainda não está disponível."),
  });

  if (overview.isLoading) return <V11ReadModelLoading />;
  if (overview.isError) {
    return (
      <V11ReadModelError
        message={overview.error instanceof Error ? overview.error.message : undefined}
        onRetry={() => void overview.refetch()}
      />
    );
  }

  const missing = missingSettings(form);
  const set = (patch: Partial<NfseSettings>) => setForm((current) => ({ ...current, ...patch }));
  const invoices = data.invoices;

  const actions = (invoice: NfseInvoice) => (
    <div className="flex flex-wrap gap-2">
      {invoice.hasPdf ? (
        <Button
          type="button"
          variant="outline"
          className="min-h-11"
          disabled={fetchFile.isPending}
          onClick={() => fetchFile.mutate({ invoiceId: invoice.id, kind: "pdf" })}
        >
          <FileDown className="mr-2 size-4" aria-hidden="true" />
          Baixar PDF
        </Button>
      ) : null}
      {invoice.hasXml ? (
        <Button
          type="button"
          variant="outline"
          className="min-h-11"
          disabled={fetchFile.isPending}
          onClick={() => fetchFile.mutate({ invoiceId: invoice.id, kind: "xml" })}
        >
          <FileText className="mr-2 size-4" aria-hidden="true" />
          Baixar XML
        </Button>
      ) : null}
      {invoice.status === "ERRO" && data.canManage ? (
        <Button
          type="button"
          className="min-h-11"
          disabled={reissue.isPending}
          onClick={() => reissue.mutate(invoice.id)}
        >
          <RotateCw className="mr-2 size-4" aria-hidden="true" />
          Reemitir
        </Button>
      ) : null}
    </div>
  );

  const detail = (invoice: NfseInvoice) =>
    invoice.reasonMessage ??
    (invoice.status === "EMITIDA" && invoice.provisionCents
      ? `Imposto provisionado no resultado: ${formatMoneyCents(invoice.provisionCents)}`
      : null);

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Financeiro"
        title="Notas fiscais"
        description="Nota de serviço (NFS-e) emitida sozinha a cada pagamento confirmado de cliente pagante."
        meta={[
          {
            label: "Emissão automática",
            value: data.flagEnabled ? "Ligada" : "Desligada",
            tone: data.flagEnabled ? "success" : "warning",
          },
          {
            label: "Ambiente",
            value: data.settings.ambiente === "PRODUCAO" ? "Produção" : "Homologação (teste)",
            tone: data.settings.ambiente === "PRODUCAO" ? "info" : "neutral",
          },
        ]}
      />

      {!data.flagEnabled ? (
        <GlassCard className="p-4 sm:p-5">
          <p className="text-sm leading-6 text-muted-foreground">
            A emissão automática está desligada: nenhuma nota é emitida e nenhum dado vai à
            prefeitura. Preencha a configuração fiscal abaixo; a Diretoria liga depois de colar o
            segredo da BrasilNFe (ou o certificado A1, no Emissor Nacional) e conferir uma nota de
            teste.
          </p>
        </GlassCard>
      ) : null}

      <section className="grid gap-4 sm:grid-cols-2 xl:grid-cols-4" aria-label="Resumo das notas">
        <MetricCard
          label="Emitidas"
          value={data.summary.emitida}
          helper={formatMoneyCents(data.summary.emittedCents)}
          icon={Receipt}
          tone="success"
        />
        <MetricCard label="Pendentes" value={data.summary.pendente} icon={Clock} tone="warning" />
        <MetricCard label="Com erro" value={data.summary.erro} icon={CircleAlert} tone="danger" />
        <MetricCard label="Canceladas" value={data.summary.cancelada} icon={Ban} tone="neutral" />
      </section>

      <ResponsiveDataView
        title="Notas"
        description="Uma nota por pagamento. Pagamento estornado ou cancelado cancela a nota."
        actions={
          <div className="w-full sm:w-52">
            <Label htmlFor="nfse-filtro" className="sr-only">
              Filtrar por situação
            </Label>
            <Select value={filter} onValueChange={setFilter}>
              <SelectTrigger
                id="nfse-filtro"
                className="min-h-11"
                aria-label="Filtrar por situação"
              >
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {STATUS_FILTERS.map((item) => (
                  <SelectItem key={item.value} value={item.value}>
                    {item.label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </div>
        }
        empty={
          invoices.length === 0 ? (
            <EmptyState
              title="Nenhuma nota por enquanto"
              description="Quando a emissão estiver ligada, cada pagamento confirmado de cliente pagante gera uma nota aqui."
              icon={Receipt}
            />
          ) : undefined
        }
        cards={
          <ul className="space-y-3">
            {invoices.map((invoice) => (
              <li key={invoice.id}>
                <GlassCard as="article" className="space-y-3 p-4">
                  <div className="flex items-start justify-between gap-3">
                    <div className="min-w-0">
                      <p className="truncate font-semibold text-foreground">
                        {invoice.tomadorName ?? "Cliente sem nome"}
                      </p>
                      <p className="text-xs text-muted-foreground">
                        {invoice.tomadorDocMasked ?? "Sem documento"}
                      </p>
                    </div>
                    <InvoiceStatus invoice={invoice} />
                  </div>
                  <dl className="grid grid-cols-2 gap-2 text-sm">
                    <div>
                      <dt className="text-xs text-muted-foreground">Valor</dt>
                      <dd className="font-medium">{formatMoneyCents(invoice.amountCents)}</dd>
                    </div>
                    <div>
                      <dt className="text-xs text-muted-foreground">Competência</dt>
                      <dd>{formatDateBR(invoice.competenceDate)}</dd>
                    </div>
                    <div>
                      <dt className="text-xs text-muted-foreground">Número</dt>
                      <dd>{invoice.invoiceNumber ?? "—"}</dd>
                    </div>
                    <div>
                      <dt className="text-xs text-muted-foreground">Verificação</dt>
                      <dd>{invoice.verificationCode ?? "—"}</dd>
                    </div>
                  </dl>
                  {invoice.accessKey ? (
                    <p className="break-all text-xs text-muted-foreground">
                      Chave de acesso: {formatAccessKey(invoice.accessKey)}
                    </p>
                  ) : null}
                  {detail(invoice) ? (
                    <p className="text-sm text-muted-foreground">{detail(invoice)}</p>
                  ) : null}
                  {actions(invoice)}
                </GlassCard>
              </li>
            ))}
          </ul>
        }
        table={
          <GlassCard className="min-w-0 overflow-x-auto p-2">
            <table className="w-full text-left text-sm">
              <caption className="sr-only">Notas fiscais de serviço</caption>
              <thead className="text-xs text-muted-foreground">
                <tr>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Cliente
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Valor
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Competência
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Situação
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Número
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Observação
                  </th>
                  <th scope="col" className="px-3 py-2 font-medium">
                    Ações
                  </th>
                </tr>
              </thead>
              <tbody>
                {invoices.map((invoice) => (
                  <tr key={invoice.id} className="border-t border-border/60 align-top">
                    <td className="px-3 py-3">
                      <p className="font-medium text-foreground">
                        {invoice.tomadorName ?? "Cliente sem nome"}
                      </p>
                      <p className="text-xs text-muted-foreground">
                        {invoice.tomadorDocMasked ?? "Sem documento"}
                      </p>
                    </td>
                    <td className="px-3 py-3">{formatMoneyCents(invoice.amountCents)}</td>
                    <td className="px-3 py-3">{formatDateBR(invoice.competenceDate)}</td>
                    <td className="px-3 py-3">
                      <InvoiceStatus invoice={invoice} />
                    </td>
                    <td className="px-3 py-3">
                      {invoice.invoiceNumber ?? "—"}
                      {invoice.verificationCode ? (
                        <p className="text-xs text-muted-foreground">{invoice.verificationCode}</p>
                      ) : null}
                      {invoice.accessKey ? (
                        <p className="max-w-[18rem] break-all text-xs text-muted-foreground">
                          Chave: {formatAccessKey(invoice.accessKey)}
                        </p>
                      ) : null}
                    </td>
                    <td className="max-w-xs px-3 py-3 text-muted-foreground">
                      {detail(invoice) ?? "—"}
                    </td>
                    <td className="px-3 py-3">{actions(invoice)}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </GlassCard>
        }
      />

      <GlassCard className="space-y-5 p-4 sm:p-6">
        <div>
          <h2 className="text-lg font-semibold text-foreground">Configuração fiscal</h2>
          <p className="mt-1 text-sm leading-6 text-muted-foreground">
            Dados do prestador usados em toda nota. Segredos não ficam aqui: o da BrasilNFe é colado
            só no ambiente do servidor e o certificado A1 vai para o cofre.
          </p>
          {missing.length > 0 ? (
            <p className="mt-2 text-sm text-warning" role="status">
              Falta preencher: {missing.join(", ")}.
            </p>
          ) : (
            <p className="mt-2 text-sm text-success" role="status">
              Configuração completa.
            </p>
          )}
        </div>

        <form
          className="grid gap-4 sm:grid-cols-2"
          onSubmit={(event) => {
            event.preventDefault();
            save.mutate();
          }}
        >
          <Field
            id="nfse-provedor"
            label="Provedor de emissão"
            hint="Emissor Nacional emite direto na Receita, sem intermediária; exige certificado A1."
          >
            <Select
              value={form.provider}
              onValueChange={(value) =>
                set({ provider: value === "EMISSOR_NACIONAL" ? "EMISSOR_NACIONAL" : "BRASILNFE" })
              }
              disabled={!data.canManage}
            >
              <SelectTrigger
                id="nfse-provedor"
                className="min-h-11"
                aria-label="Provedor de emissão"
              >
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                {(Object.keys(NFSE_PROVIDER_LABEL) as NfseProvider[]).map((value) => (
                  <SelectItem key={value} value={value}>
                    {NFSE_PROVIDER_LABEL[value]}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          <Field id="nfse-cnpj" label="CNPJ do prestador" hint="Somente números ou com pontuação.">
            <Input
              id="nfse-cnpj"
              className="min-h-11"
              inputMode="numeric"
              autoComplete="off"
              value={form.cnpjPrestador}
              onChange={(event) => set({ cnpjPrestador: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field id="nfse-im" label="Inscrição municipal">
            <Input
              id="nfse-im"
              className="min-h-11"
              autoComplete="off"
              value={form.inscricaoMunicipal}
              onChange={(event) => set({ inscricaoMunicipal: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field
            id="nfse-servico"
            label="Código do serviço"
            hint="Item da lista de serviços (LC 116), com 4 a 6 números."
          >
            <Input
              id="nfse-servico"
              className="min-h-11"
              inputMode="numeric"
              value={form.itemListaServico}
              onChange={(event) => set({ itemListaServico: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field id="nfse-cnae" label="CNAE" hint="7 números.">
            <Input
              id="nfse-cnae"
              className="min-h-11"
              inputMode="numeric"
              value={form.codigoCnae}
              onChange={(event) => set({ codigoCnae: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field
            id="nfse-trib"
            label="Código de tributação do município"
            hint="Opcional; só algumas prefeituras pedem."
          >
            <Input
              id="nfse-trib"
              className="min-h-11"
              value={form.codigoTributacaoMunicipio}
              onChange={(event) => set({ codigoTributacaoMunicipio: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field id="nfse-ibge" label="Município da prestação (código IBGE)" hint="7 números.">
            <Input
              id="nfse-ibge"
              className="min-h-11"
              inputMode="numeric"
              value={form.municipioPrestacaoIbge}
              onChange={(event) => set({ municipioPrestacaoIbge: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field id="nfse-aliquota" label="Alíquota de ISS (%)" hint="Exemplo: 3 ou 3,5.">
            <Input
              id="nfse-aliquota"
              className="min-h-11"
              inputMode="decimal"
              value={form.aliquotaIss}
              onChange={(event) => set({ aliquotaIss: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <Field id="nfse-regime" label="Regime tributário">
            <Select
              value={form.regimeTributario || undefined}
              onValueChange={(value) => set({ regimeTributario: value })}
              disabled={!data.canManage}
            >
              <SelectTrigger id="nfse-regime" className="min-h-11" aria-label="Regime tributário">
                <SelectValue placeholder="Escolha o regime" />
              </SelectTrigger>
              <SelectContent>
                {Object.entries(NFSE_REGIME_LABEL).map(([value, label]) => (
                  <SelectItem key={value} value={value}>
                    {label}
                  </SelectItem>
                ))}
              </SelectContent>
            </Select>
          </Field>
          {form.provider === "EMISSOR_NACIONAL" ? (
            <>
              <Field
                id="nfse-trib-nacional"
                label="Código de tributação nacional"
                hint="6 números."
              >
                <Input
                  id="nfse-trib-nacional"
                  className="min-h-11"
                  inputMode="numeric"
                  maxLength={6}
                  value={form.codigoTributacaoNacional}
                  onChange={(event) =>
                    set({ codigoTributacaoNacional: event.target.value.replace(/\D/g, "") })
                  }
                  disabled={!data.canManage}
                />
              </Field>
              <Field id="nfse-nbs" label="NBS" hint="9 números.">
                <Input
                  id="nfse-nbs"
                  className="min-h-11"
                  inputMode="numeric"
                  maxLength={9}
                  value={form.codigoNbs}
                  onChange={(event) => set({ codigoNbs: event.target.value.replace(/\D/g, "") })}
                  disabled={!data.canManage}
                />
              </Field>
              <Field
                id="nfse-serie"
                label="Série da nota"
                hint="Só números (até 5), por exemplo 1."
              >
                <Input
                  id="nfse-serie"
                  className="min-h-11"
                  inputMode="numeric"
                  maxLength={5}
                  value={form.serieRps}
                  onChange={(event) => set({ serieRps: event.target.value.replace(/\D/g, "") })}
                  disabled={!data.canManage}
                />
              </Field>
            </>
          ) : null}
          <div className="sm:col-span-2">
            <Field
              id="nfse-descricao"
              label="Descrição padrão do serviço"
              hint="Texto que sai em todas as notas de telemedicina."
            >
              <Textarea
                id="nfse-descricao"
                rows={3}
                value={form.serviceDescription}
                onChange={(event) => set({ serviceDescription: event.target.value })}
                disabled={!data.canManage}
              />
            </Field>
          </div>
          <Field id="nfse-ambiente" label="Ambiente">
            <Select
              value={form.ambiente}
              onValueChange={(value) =>
                set({ ambiente: value === "PRODUCAO" ? "PRODUCAO" : "HOMOLOGACAO" })
              }
              disabled={!data.canManage}
            >
              <SelectTrigger id="nfse-ambiente" className="min-h-11" aria-label="Ambiente">
                <SelectValue />
              </SelectTrigger>
              <SelectContent>
                <SelectItem value="HOMOLOGACAO">Homologação (teste, sem valor fiscal)</SelectItem>
                <SelectItem value="PRODUCAO">Produção (nota real)</SelectItem>
              </SelectContent>
            </Select>
          </Field>
          <Field
            id="nfse-inicio"
            label="Emitir a partir de"
            hint="Pagamentos anteriores a esta data nunca geram nota."
          >
            <Input
              id="nfse-inicio"
              type="date"
              className="min-h-11"
              value={form.emitFrom}
              onChange={(event) => set({ emitFrom: event.target.value })}
              disabled={!data.canManage}
            />
          </Field>
          <div className="sm:col-span-2">
            {data.canManage ? (
              <Button type="submit" className="min-h-11 w-full sm:w-auto" disabled={save.isPending}>
                {save.isPending ? "Salvando..." : "Salvar configuração"}
              </Button>
            ) : (
              <p className="text-sm text-muted-foreground">
                Só quem gere o financeiro altera estes dados.
              </p>
            )}
          </div>
        </form>
      </GlassCard>

      {form.provider === "EMISSOR_NACIONAL" && empresaId ? (
        <CertificateCard empresaId={empresaId} canManage={data.canManage} />
      ) : null}
    </div>
  );
}
