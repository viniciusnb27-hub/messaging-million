import { useQuery } from "@tanstack/react-query";
import { CalendarClock, Phone } from "lucide-react";
import { Button } from "@/components/ui/button";
import { StatusBadge } from "@/components/eva";
import {
  ClientStatusBadge,
  EmptyDataState,
  ErrorDataState,
  LoadingState,
  type ClientStatus,
} from "@/components/eva/ds";
import { useEvaNextBestActions } from "@/hooks/useEvaCrmIntelligence";
import { fetchClientStatuses } from "@/lib/eva/lead-ownership";
import { useEvaCustomerFicha360, type EvaFicha360Item } from "@/lib/eva/operating-core";
import { formatCents } from "@/lib/eva/seller-sale";
import { fetchAgenda } from "@/lib/eva/seller-tools-client";
import type { ClienteTabProps } from "@/lib/eva/vender/contract";

const dateTime = (value: string) => {
  const parsed = new Date(value);
  return Number.isNaN(parsed.getTime()) ? value : parsed.toLocaleString("pt-BR");
};

/** O que o vendedor deve fazer, em uma frase, para cada status do cliente. */
export function statusGuidance(status: ClientStatus | null): string {
  switch (status) {
    case "INADIMPLENTE":
      return "Pagamento em atraso. Fale com o cliente hoje e lembre da parcela; não ofereça nada novo antes disso.";
    case "SUSPENSO":
      return "Plano suspenso. Descubra o motivo na conversa e ajude o cliente a regularizar.";
    case "CANCELADO":
      return "Plano cancelado. Só volte a falar se houver um bom motivo; se quiser retomar, faça uma proposta nova.";
    case "DEGUSTACAO":
      return "Cliente em degustação. Pergunte se está gostando e ofereça o plano pago antes de acabar.";
    case "CORTESIA":
      return "Cliente em cortesia. Mostre o valor do serviço e ofereça o plano pago.";
    case "PAGANTE":
      return "Cliente em dia. Mantenha contato, confirme que está usando e, perto da renovação, ofereça um upgrade.";
    case "DEPENDENTE":
      return "Dependente de outro titular. Fale com o titular para qualquer mudança de plano.";
    case "OPORTUNIDADE":
      return "Ainda não comprou. Volte à aba Venda e envie a proposta.";
    default:
      return "Sem status definido ainda. Confirme na conversa se o cliente já contratou.";
  }
}

const OPEN_INSTALLMENT = new Set(["pending", "overdue", "partial"]);

const isOpenInstallment = (item: EvaFicha360Item) =>
  item.kind === "installment" && OPEN_INSTALLMENT.has((item.status ?? "").toLowerCase());

const INSTALLMENT_STATUS: Record<string, string> = {
  pending: "A vencer",
  overdue: "Vencida",
  partial: "Paga em parte",
};

const CONTRACT_STATUS: Record<string, string> = {
  active: "Ativo",
  pending: "Pendente",
  suspended: "Suspenso",
  cancelled: "Cancelado",
  canceled: "Cancelado",
  expired: "Vencido",
  trial: "Em teste",
};

const priorityTone = (priority: string) =>
  priority === "CRITICAL" || priority === "HIGH" ? ("warning" as const) : ("neutral" as const);

function Section({ title, children }: { title: string; children: React.ReactNode }) {
  return (
    <div className="space-y-3 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-3 sm:p-4">
      <h3 className="font-semibold">{title}</h3>
      {children}
    </div>
  );
}

/**
 * Aba "Cliente" do cockpit: tudo em leitura. Status, contratos, cobrança aberta, próximas ações,
 * agenda do lead e histórico, cada bloco com a frase do que fazer. Não gera cobrança nem PIX.
 */
export function ClienteTab({ empresaId, leadId, contactName, contactNumber }: ClienteTabProps) {
  const status = useQuery({
    queryKey: ["vender-cliente-status", empresaId, leadId],
    staleTime: 15_000,
    retry: false,
    queryFn: async () =>
      (await fetchClientStatuses(empresaId, [leadId])).byClient.get(leadId) ?? null,
  });
  const ficha = useEvaCustomerFicha360(empresaId, leadId);
  const nextActions = useEvaNextBestActions(empresaId, leadId);
  const agenda = useQuery({
    queryKey: ["vender-cliente-agenda", empresaId],
    staleTime: 30_000,
    retry: false,
    queryFn: () => fetchAgenda(empresaId),
  });

  if (ficha.isLoading || status.isLoading) {
    return <LoadingState rows={2} label="Carregando o cliente" />;
  }
  if (ficha.isError) {
    return (
      <ErrorDataState
        title="Não foi possível carregar o cliente"
        onRetry={() => void ficha.refetch()}
      />
    );
  }

  const clientStatus = status.data ?? null;
  const timeline = ficha.data?.timeline ?? [];
  const contracts = timeline.filter((item) => item.kind === "contract");
  const open = timeline.filter(isOpenInstallment);
  const history = timeline.filter((item) => item.kind !== "lead").slice(0, 6);
  const proposals = nextActions.data?.proposals ?? [];
  const leadAgenda = (agenda.data?.items ?? []).filter(
    (item) => item.leadId === leadId && item.status === "open",
  );
  const phoneDigits = (contactNumber ?? "").replace(/\D/g, "");

  return (
    <div className="space-y-4">
      <div className="space-y-3 rounded-[1.35rem] border border-eva-v-border bg-eva-v-surface-raised p-3 sm:p-4">
        <div className="flex flex-wrap items-center gap-2">
          <h2 className="font-semibold">{contactName ?? "Cliente"}</h2>
          <ClientStatusBadge status={clientStatus} />
        </div>
        <p className="text-sm text-muted-foreground">
          {status.isError
            ? "Não foi possível ler o status do cliente agora. Tente de novo em instantes."
            : statusGuidance(clientStatus)}
        </p>
        {phoneDigits ? (
          <Button asChild variant="outline" className="min-h-11">
            <a href={`tel:+${phoneDigits.length <= 11 ? `55${phoneDigits}` : phoneDigits}`}>
              <Phone className="mr-2 size-4" aria-hidden="true" />
              Ligar
            </a>
          </Button>
        ) : null}
      </div>

      <Section title="Cobrança em aberto">
        {open.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Nenhuma parcela em aberto. Não há nada a cobrar deste cliente agora.
          </p>
        ) : (
          <>
            <p className="text-sm text-muted-foreground">
              Parcelas ainda não pagas. Lembre o cliente pela conversa; quem gera a cobrança é o
              financeiro.
            </p>
            <ul className="divide-y divide-border/60">
              {open.map((item) => (
                <li
                  key={item.refId ?? item.at}
                  className="flex flex-wrap items-center justify-between gap-2 py-3 text-sm"
                >
                  <span>
                    {item.title} · {dateTime(item.at)}
                  </span>
                  <span className="flex items-center gap-2">
                    {typeof item.amountCents === "number" ? (
                      <span className="font-medium">{formatCents(item.amountCents)}</span>
                    ) : null}
                    <StatusBadge tone={item.status === "overdue" ? "danger" : "warning"}>
                      {INSTALLMENT_STATUS[(item.status ?? "").toLowerCase()] ?? "Em aberto"}
                    </StatusBadge>
                  </span>
                </li>
              ))}
            </ul>
            <p className="text-xs text-muted-foreground">
              Para o PIX, peça ao financeiro que reenvie a cobrança ou oriente o cliente a abrir o
              portal dele.
            </p>
          </>
        )}
      </Section>

      <Section title="Contratos">
        {contracts.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Este cliente ainda não tem contrato. Quando a primeira proposta for paga, ele aparece
            aqui.
          </p>
        ) : (
          <ul className="divide-y divide-border/60">
            {contracts.map((item) => (
              <li
                key={item.refId ?? item.at}
                className="flex flex-wrap items-center justify-between gap-2 py-3 text-sm"
              >
                <span>
                  {item.title} · desde {dateTime(item.at)}
                </span>
                <span className="flex items-center gap-2">
                  {typeof item.amountCents === "number" ? (
                    <span className="font-medium">{formatCents(item.amountCents)}</span>
                  ) : null}
                  {CONTRACT_STATUS[(item.status ?? "").toLowerCase()] ? (
                    <StatusBadge tone="neutral">
                      {CONTRACT_STATUS[(item.status ?? "").toLowerCase()]}
                    </StatusBadge>
                  ) : null}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="O que fazer a seguir">
        {nextActions.isLoading ? (
          <p className="text-sm text-muted-foreground">Buscando sugestões…</p>
        ) : nextActions.isError ? (
          <p className="text-sm text-muted-foreground">
            As sugestões não carregaram agora. Siga a orientação do topo desta aba.
          </p>
        ) : proposals.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Nenhuma sugestão da Eva para este cliente. Se quiser, marque você mesmo a próxima ação.
          </p>
        ) : (
          <ul className="space-y-2">
            {proposals.slice(0, 5).map((proposal) => (
              <li
                key={proposal.proposalId}
                className="flex flex-wrap items-start justify-between gap-2 rounded-[0.9rem] border border-eva-v-border p-3 text-sm"
              >
                <span className="min-w-0 flex-1">{proposal.reason}</span>
                <StatusBadge tone={priorityTone(proposal.priority)}>
                  {proposal.priority === "CRITICAL" || proposal.priority === "HIGH"
                    ? "Urgente"
                    : "Normal"}
                </StatusBadge>
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Agenda deste cliente">
        {agenda.isError ? (
          <p className="text-sm text-muted-foreground">
            Não foi possível carregar a agenda agora.{" "}
            <button
              type="button"
              className="min-h-11 underline"
              onClick={() => void agenda.refetch()}
            >
              Tentar novamente
            </button>
          </p>
        ) : leadAgenda.length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Nada agendado com este cliente. Marque um retorno para não esquecer.
          </p>
        ) : (
          <ul className="space-y-2">
            {leadAgenda.map((item) => (
              <li key={item.id} className="flex items-start gap-2 text-sm">
                <CalendarClock className="mt-0.5 size-4 shrink-0" aria-hidden="true" />
                <span>
                  {dateTime(item.dueAt)}
                  {item.note ? ` · ${item.note}` : ""}
                  {item.overdue ? " · atrasado" : ""}
                </span>
              </li>
            ))}
          </ul>
        )}
      </Section>

      <Section title="Histórico recente">
        {history.length === 0 ? (
          <EmptyDataState
            title="Sem histórico ainda"
            description="Conversas, pagamentos e contratos deste cliente aparecem aqui em ordem."
          />
        ) : (
          <ul className="divide-y divide-border/60">
            {history.map((item) => (
              <li
                key={`${item.kind}-${item.refId ?? item.at}`}
                className="flex flex-wrap justify-between gap-2 py-2 text-sm"
              >
                <span>{item.title}</span>
                <span className="text-xs text-muted-foreground">{dateTime(item.at)}</span>
              </li>
            ))}
          </ul>
        )}
      </Section>
    </div>
  );
}
