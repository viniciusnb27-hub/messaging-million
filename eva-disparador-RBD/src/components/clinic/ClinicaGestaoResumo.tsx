import { Link } from "react-router-dom";
import { Coins, HandCoins, HeartPulse, Percent, TrendingUp } from "lucide-react";
import { GlassCard } from "@/components/eva";
import {
  EmptyDataState,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
  ResponsiveTable,
} from "@/components/eva/ds";
import {
  isClinicaGestaoSemAcesso,
  mesAtualGestao,
  useClinicaGestaoResumo,
  type ClinicaGestaoOrigem,
  type ClinicaGestaoUnidade,
} from "@/lib/eva/clinica-gestao-client";
import { formatMoneyCents } from "@/lib/eva/v11/format";

/** Percentual entre etapas, limitado a 100% (as etapas do mês não são uma coorte fechada). */
function pct(parte: number, total: number): string {
  if (total <= 0) return "—";
  const valor = Math.min(100, (100 * parte) / total);
  return `${valor.toLocaleString("pt-BR", { maximumFractionDigits: 1 })}%`;
}

function Atalho({ href, children }: { href: string; children: string }) {
  return (
    <Link to={href} className="mt-2 inline-block text-xs font-medium text-primary hover:underline">
      {children}
    </Link>
  );
}

function mesPorExtenso(mes: string): string {
  const [ano, m] = mes.split("-").map(Number);
  if (!ano || !m) return mes;
  return new Date(ano, m - 1, 1).toLocaleDateString("pt-BR", { month: "long", year: "numeric" });
}

/** Topo da tela Clínica EVA: resultado, funil e franquias da MobiMedical no mês (só leitura). */
export function ClinicaGestaoResumo({ empresaId }: { empresaId?: string | null }) {
  const mes = mesAtualGestao();
  const query = useClinicaGestaoResumo(empresaId, mes);

  // Sem empresa carregada ou sem acesso gerencial ao Financeiro: o topo não aparece (nem erro).
  if (!empresaId) return null;
  if (query.isError && isClinicaGestaoSemAcesso(query.error)) return null;
  // TanStack v5: query desabilitada fica isPending com isLoading=false; tratar como carregando.
  if (query.isPending) return <LoadingState rows={4} label="Carregando a gestão da MobiMedical" />;
  if (query.isError || !query.data) {
    return (
      <ErrorDataState
        compact
        title="Não foi possível carregar a gestão da MobiMedical"
        onRetry={() => void query.refetch()}
      />
    );
  }

  const { resultado: r, funil, porOrigem, porUnidade } = query.data;
  const variacao = r.variacaoVidas;
  const semReferencia = r.custoLsxCentavos == null;

  const origemColumns = [
    {
      key: "origem",
      header: "Origem",
      primary: true,
      cell: (o: ClinicaGestaoOrigem) =>
        [o.origem, o.canal, o.utmSource].filter(Boolean).join(" · "),
    },
    { key: "pre", header: "Pré-cadastro", cell: (o: ClinicaGestaoOrigem) => o.preCadastro },
    {
      key: "cad",
      header: "Cadastro no portal",
      cell: (o: ClinicaGestaoOrigem) => o.cadastroPortal,
    },
    { key: "free", header: "Consulta grátis", cell: (o: ClinicaGestaoOrigem) => o.consultaGratis },
    { key: "pago", header: "Plano pago", cell: (o: ClinicaGestaoOrigem) => o.planoPago },
    {
      key: "conv",
      header: "Do pré-cadastro ao plano",
      cell: (o: ClinicaGestaoOrigem) => pct(o.planoPago, o.preCadastro),
    },
  ];
  const unidadeColumns = [
    { key: "nome", header: "Unidade", primary: true, cell: (u: ClinicaGestaoUnidade) => u.nome },
    { key: "vidas", header: "Vidas", cell: (u: ClinicaGestaoUnidade) => u.vidas },
    {
      key: "receita",
      header: "Receita do mês",
      cell: (u: ClinicaGestaoUnidade) => formatMoneyCents(u.receitaCentavos),
    },
    {
      key: "leads",
      header: "Leads recebidos",
      cell: (u: ClinicaGestaoUnidade) => u.leadsRecebidos,
    },
    {
      key: "conv",
      header: "Conversão",
      cell: (u: ClinicaGestaoUnidade) =>
        u.conversaoPct == null
          ? "—"
          : `${u.conversaoPct.toLocaleString("pt-BR", { maximumFractionDigits: 1 })}%`,
    },
  ];

  const etapas = [
    { rotulo: "Pré-cadastro (site)", valor: funil.preCadastro },
    { rotulo: "Cadastro no portal", valor: funil.cadastroPortal },
    { rotulo: "Consulta grátis usada", valor: funil.consultaGratis },
    { rotulo: "Plano pago (1ª compra)", valor: funil.planoPago },
  ];

  return (
    <div className="space-y-6" data-testid="clinica-gestao-resumo">
      <section aria-labelledby="clinica-resultado" className="space-y-3">
        <div>
          <h2 id="clinica-resultado" className="text-lg font-semibold">
            Resultado da MobiMedical
          </h2>
          <p className="text-sm text-muted-foreground">
            {mesPorExtenso(query.data.mes)}. Margem = receita − custo LSX − repasse das franquias,
            antes de imposto.
          </p>
        </div>
        <KpiGrid>
          <div>
            <KpiCard
              label="Vidas ativas"
              value={r.vidasAtivas.toLocaleString("pt-BR")}
              helper="Vidas cobertas por contratos ativos"
              delta={`${variacao > 0 ? "+" : ""}${variacao} no mês`}
              icon={HeartPulse}
              tone="info"
            />
            <Atalho href="/financeiro">Ver no Financeiro</Atalho>
          </div>
          <div>
            <KpiCard
              label="Receita do mês"
              value={formatMoneyCents(r.receitaCentavos)}
              helper="Pagamentos confirmados no mês"
              icon={Coins}
              tone="success"
            />
            <Atalho href="/financeiro/dre">Ver o DRE</Atalho>
          </div>
          <div>
            <KpiCard
              label="Custo LSX"
              value={semReferencia ? "Sem referência" : formatMoneyCents(r.custoLsxCentavos)}
              helper={
                semReferencia
                  ? "Falta aprovar o custo LSX por vida"
                  : `${r.vidasAtivas} vidas × ${formatMoneyCents(r.custoPorVidaCentavos)} (${r.referenciaLsx})`
              }
              icon={TrendingUp}
              tone={semReferencia ? "warning" : "neutral"}
            />
            <Atalho href="/gestao/equipe?aba=revendas">Ver as revendas</Atalho>
          </div>
          <div>
            <KpiCard
              label="Margem"
              value={
                r.margemCentavos == null ? "Sem referência" : formatMoneyCents(r.margemCentavos)
              }
              helper="Receita menos custo LSX e repasse"
              icon={Percent}
              tone={r.margemCentavos != null && r.margemCentavos < 0 ? "danger" : "success"}
            />
            <Atalho href="/financeiro/dre">Ver o DRE</Atalho>
          </div>
        </KpiGrid>
        <GlassCard className="flex flex-wrap items-center justify-between gap-3 p-4">
          <div className="flex items-center gap-3">
            <HandCoins className="size-5 text-primary" />
            <div>
              <p className="text-sm font-medium">
                Repasse das franquias ({r.repasseBps / 100}% do lucro):{" "}
                {formatMoneyCents(r.repasseCentavos)}
              </p>
              <p className="text-xs text-muted-foreground">
                Prévia do mês; crédito e repasse seguem pausados até a conciliação.
                {r.repasseLinhasSemBase > 0
                  ? ` ${r.repasseLinhasSemBase} pagamento(s) ainda sem base para calcular.`
                  : ""}
              </p>
            </div>
          </div>
          <Atalho href="/gestao/equipe?aba=revendas">Ver as revendas e o repasse</Atalho>
        </GlassCard>
      </section>

      <section aria-labelledby="clinica-funil" className="space-y-3">
        <div>
          <h2 id="clinica-funil" className="text-lg font-semibold">
            Funil
          </h2>
          <p className="text-sm text-muted-foreground">
            Do pré-cadastro no site ao plano pago, no mês. A conversão mostra quantos passaram de
            uma etapa para a próxima.
          </p>
        </div>
        <ol className="grid gap-3 md:grid-cols-4">
          {etapas.map((etapa, i) => (
            <li key={etapa.rotulo}>
              <GlassCard className="p-4">
                <p className="text-xs text-muted-foreground">{etapa.rotulo}</p>
                <p className="mt-2 text-2xl font-semibold">{etapa.valor.toLocaleString("pt-BR")}</p>
                <p className="mt-1 text-xs text-muted-foreground">
                  {i === 0
                    ? "Entrada do funil"
                    : `${pct(etapa.valor, etapas[i - 1].valor)} da etapa anterior`}
                </p>
              </GlassCard>
            </li>
          ))}
        </ol>
        <ResponsiveTable
          caption="Funil por origem"
          columns={origemColumns}
          rows={porOrigem}
          getRowKey={(o) => `${o.origem}|${o.canal ?? ""}|${o.utmSource ?? ""}`}
          empty={
            <EmptyDataState description="Nenhuma origem de cliente registrada ainda neste mês." />
          }
        />
      </section>

      <section aria-labelledby="clinica-franquias" className="space-y-3">
        <div className="flex flex-wrap items-end justify-between gap-2">
          <div>
            <h2 id="clinica-franquias" className="text-lg font-semibold">
              Por franquia/revenda
            </h2>
            <p className="text-sm text-muted-foreground">
              Conversão = leads recebidos no mês que fizeram a 1ª compra no mês ÷ leads recebidos no
              mês. Mensalidade de cliente antigo não conta.
            </p>
          </div>
          <Atalho href="/gestao/franquias">Abrir franquias</Atalho>
        </div>
        <ResponsiveTable
          caption="Resultado por franquia e revenda"
          columns={unidadeColumns}
          rows={porUnidade}
          getRowKey={(u) => u.unidadeId}
          empty={<EmptyDataState description="Nenhuma franquia ou revenda ativa cadastrada." />}
        />
      </section>
    </div>
  );
}
