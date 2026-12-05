import { useState } from "react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { formatMoneyCents } from "@/lib/eva/v11/format";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import {
  FLAG_FRANQUIA_COMISSAO,
  FLAG_FRANQUIA_DESCONTO,
  descreverErroUnidade,
  useComissaoPrevista,
  useDecidirDesconto,
  useDescontos,
  useSolicitarDesconto,
  type PainelUnidade,
} from "@/lib/eva/franquia-unidade-client";

const TOM_DESCONTO = { pendente: "warning", aprovado: "success", recusado: "danger" } as const;

/** Equipe da unidade com papel, tipo de contrato, disponibilidade e meta do mês. */
export function EquipeMetasCard({ painel }: { painel: PainelUnidade }) {
  const equipe = painel.equipe ?? [];
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="border-b border-border/70 px-5 py-4 sm:px-6">
        <h2 className="font-semibold">Equipe e metas do mês</h2>
        <p className="mt-1 text-sm text-muted-foreground">
          {painel.escopo === "vendedor"
            ? "Aqui aparece só a sua linha."
            : "Papel, contrato, disponibilidade e meta de cada pessoa."}
        </p>
      </div>
      {equipe.length ? (
        <div className="divide-y divide-border/60">
          {equipe.map((membro) => (
            <div
              key={membro.userId}
              className="flex flex-wrap items-center justify-between gap-3 px-5 py-4 sm:px-6"
            >
              <div className="min-w-0">
                <p className="truncate font-medium">{membro.nome}</p>
                <p className="mt-1 text-sm text-muted-foreground">
                  Meta {formatMoneyCents(membro.metaCents)}
                  {membro.metaOrigem === "padrao_franquia" ? " (padrão da franquia)" : ""}
                </p>
              </div>
              <div className="flex flex-wrap items-center gap-2">
                <StatusBadge tone="info">
                  {membro.papel === "supervisor" ? "Supervisor" : "Vendedor"}
                </StatusBadge>
                <StatusBadge tone="neutral">
                  {membro.indicador
                    ? `Indicador ${membro.tipoContrato}`
                    : (membro.tipoContrato ?? "Sem tipo")}
                </StatusBadge>
                <StatusBadge tone={membro.disponivel ? "success" : "warning"}>
                  {!membro.ativo ? "Pausado" : membro.disponivel ? "Disponível" : "Indisponível"}
                </StatusBadge>
              </div>
            </div>
          ))}
        </div>
      ) : (
        <p className="px-5 py-7 text-sm text-muted-foreground">Nenhuma pessoa na equipe ainda.</p>
      )}
    </GlassCard>
  );
}

/** Comissão prevista em linguagem simples. Só mostra: não paga nem lança nada. */
export function ComissaoPrevistaCard({
  empresaId,
  unitId,
}: {
  empresaId: string | null;
  unitId: string | null;
}) {
  const runtime = useEvaV11Runtime();
  const query = useComissaoPrevista(
    empresaId,
    unitId,
    hasEvaV11Flag(runtime.data, FLAG_FRANQUIA_COMISSAO),
  );
  const dados = query.data;
  if (!dados?.enabled) return null;
  const vendedores = dados.vendedores ?? [];
  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="border-b border-border/70 px-5 py-4 sm:px-6">
        <h2 className="font-semibold">Comissão prevista</h2>
        <p className="mt-1 text-sm text-muted-foreground">
          A comissão sai de uma mensalidade, em 3 parcelas. É uma prévia: a franquia paga fora da
          EVA.
        </p>
        <p className="mt-2 text-sm">
          A receber no mês:{" "}
          <strong>{formatMoneyCents(dados.totais?.comissaoDoMesCents ?? 0)}</strong>
          {" · "}Previsto nos próximos meses:{" "}
          <strong>{formatMoneyCents(dados.totais?.comissaoPrevistaCents ?? 0)}</strong>
        </p>
      </div>
      {vendedores.length ? (
        <div className="divide-y divide-border/60">
          {vendedores.map((vendedor) => (
            <div
              key={vendedor.userId}
              className="flex flex-wrap items-center justify-between gap-3 px-5 py-4 sm:px-6"
            >
              <div className="min-w-0">
                <p className="truncate font-medium">{vendedor.nome}</p>
                <p className="mt-1 text-sm text-muted-foreground">
                  {vendedor.vendasPagasNoMes} venda(s) paga(s) · produção{" "}
                  {formatMoneyCents(vendedor.producaoCents)}
                </p>
              </div>
              <div className="text-right text-sm">
                {vendedor.status === "tipo_contrato_pendente" ? (
                  <StatusBadge tone="warning">Falta o tipo de contrato</StatusBadge>
                ) : (
                  <>
                    <p>No mês: {formatMoneyCents(vendedor.comissaoDoMesCents)}</p>
                    <p className="text-muted-foreground">
                      Previsto: {formatMoneyCents(vendedor.comissaoPrevistaCents)}
                    </p>
                  </>
                )}
              </div>
            </div>
          ))}
        </div>
      ) : (
        <p className="px-5 py-7 text-sm text-muted-foreground">Ainda não há vendas pagas.</p>
      )}
    </GlassCard>
  );
}

/** Pedidos de desconto: o vendedor pede, o supervisor decide (não aprova o próprio pedido). */
export function DescontosCard({
  empresaId,
  unitId,
  leads,
  podeDecidir,
}: {
  empresaId: string | null;
  unitId: string | null;
  leads?: Array<{ id: string; name: string }>;
  podeDecidir: boolean;
}) {
  const runtime = useEvaV11Runtime();
  const lista = useDescontos(
    empresaId,
    unitId,
    hasEvaV11Flag(runtime.data, FLAG_FRANQUIA_DESCONTO),
  );
  const solicitar = useSolicitarDesconto(empresaId, unitId);
  const decidir = useDecidirDesconto(empresaId);
  const [leadId, setLeadId] = useState("");
  const [percentual, setPercentual] = useState("");
  const [motivo, setMotivo] = useState("");
  const [erro, setErro] = useState<string | null>(null);
  if (!lista.data?.enabled) return null;
  const pedidos = lista.data.pedidos ?? [];

  async function enviar() {
    setErro(null);
    try {
      await solicitar.mutateAsync({
        leadId,
        descontoPercent: Number(percentual.replace(",", ".")),
        motivo: motivo.trim(),
      });
      setLeadId("");
      setPercentual("");
      setMotivo("");
    } catch (error) {
      setErro(descreverErroUnidade(error));
    }
  }

  async function decisao(pedidoId: string, aprovar: boolean) {
    setErro(null);
    try {
      await decidir.mutateAsync({ pedidoId, aprovar });
    } catch (error) {
      setErro(descreverErroUnidade(error));
    }
  }

  return (
    <GlassCard className="overflow-hidden p-0">
      <div className="border-b border-border/70 px-5 py-4 sm:px-6">
        <h2 className="font-semibold">Descontos</h2>
        <p className="mt-1 text-sm text-muted-foreground">
          Desconto só vale depois que o supervisor aprova. Aplicar o valor na venda é feito pelo
          financeiro.
        </p>
      </div>
      {leads?.length ? (
        <div className="flex flex-wrap items-end gap-2 border-b border-border/60 px-5 py-4 sm:px-6">
          <select
            aria-label="Cliente do desconto"
            value={leadId}
            onChange={(event) => setLeadId(event.target.value)}
            className="h-10 rounded-md border border-border bg-background px-3 text-sm"
          >
            <option value="">Escolha o cliente</option>
            {leads.map((lead) => (
              <option key={lead.id} value={lead.id}>
                {lead.name}
              </option>
            ))}
          </select>
          <Input
            aria-label="Desconto em porcentagem"
            className="w-28"
            inputMode="decimal"
            placeholder="% (1 a 50)"
            value={percentual}
            onChange={(event) => setPercentual(event.target.value)}
          />
          <Input
            aria-label="Motivo do desconto"
            className="min-w-48 flex-1"
            placeholder="Motivo"
            value={motivo}
            onChange={(event) => setMotivo(event.target.value)}
          />
          <Button
            type="button"
            disabled={!leadId || !percentual || motivo.trim().length < 5 || solicitar.isPending}
            onClick={() => void enviar()}
          >
            Pedir desconto
          </Button>
        </div>
      ) : null}
      {erro ? (
        <p role="alert" className="px-5 pt-4 text-sm text-destructive sm:px-6">
          {erro}
        </p>
      ) : null}
      {pedidos.length ? (
        <div className="divide-y divide-border/60">
          {pedidos.map((pedido) => (
            <div
              key={pedido.pedidoId}
              className="flex flex-wrap items-center justify-between gap-3 px-5 py-4 sm:px-6"
            >
              <div className="min-w-0">
                <p className="truncate font-medium">
                  {pedido.lead} · {(pedido.descontoBps / 100).toLocaleString("pt-BR")}%
                </p>
                <p className="mt-1 text-sm text-muted-foreground">
                  Pedido de {pedido.solicitante}: {pedido.motivo}
                </p>
              </div>
              <div className="flex items-center gap-2">
                <StatusBadge tone={TOM_DESCONTO[pedido.status] ?? "neutral"}>
                  {pedido.status === "pendente"
                    ? "Pendente"
                    : pedido.status === "aprovado"
                      ? "Aprovado"
                      : "Recusado"}
                </StatusBadge>
                {podeDecidir && pedido.status === "pendente" ? (
                  <>
                    <Button
                      type="button"
                      size="sm"
                      disabled={decidir.isPending}
                      onClick={() => void decisao(pedido.pedidoId, true)}
                    >
                      Aprovar
                    </Button>
                    <Button
                      type="button"
                      size="sm"
                      variant="outline"
                      disabled={decidir.isPending}
                      onClick={() => void decisao(pedido.pedidoId, false)}
                    >
                      Recusar
                    </Button>
                  </>
                ) : null}
              </div>
            </div>
          ))}
        </div>
      ) : (
        <p className="px-5 py-7 text-sm text-muted-foreground">Nenhum pedido de desconto.</p>
      )}
    </GlassCard>
  );
}
