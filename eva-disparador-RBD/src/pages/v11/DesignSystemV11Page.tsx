import { useState, type ReactNode } from "react";
import { Activity, Users, Wallet } from "lucide-react";
import { MemoryRouter } from "react-router-dom";
import { Button } from "@/components/ui/button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { BottomSheet } from "@/components/eva/vender/BottomSheet";
import { VenderWorkspaceShell } from "@/components/eva/vender/VenderWorkspaceShell";
import { VENDER_TOKENS } from "@/lib/eva/vender/contract";
import { GlassCard } from "@/components/eva";
import {
  CLIENT_STATUSES,
  ClientStatusBadge,
  ConfirmAction,
  DirectoriaPageHeader,
  EmptyDataState,
  ErrorDataState,
  FILTER_BAR_DEFAULT,
  FilterBar,
  KpiCard,
  KpiGrid,
  LoadingState,
  Pagination,
  ResponsiveTable,
  type FilterBarValue,
  type ResponsiveColumn,
} from "@/components/eva/ds";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";

/** Tokens do DESIGN-V1 além dos 8 do contrato. */
const VENDER_EXTRA_TOKENS = ["--eva-v-surface-sunken", "--eva-v-action-soft"] as const;

type SampleRow = { id: string; nome: string; status: string; dono: string; canal: string };

const SAMPLE: SampleRow[] = [
  { id: "1", nome: "Clínica Aurora", status: "PAGANTE", dono: "Eva interno", canal: "Site" },
  {
    id: "2",
    nome: "Dr. Paulo Mendes",
    status: "DEGUSTACAO",
    dono: "Vendedor",
    canal: "Anúncio Meta",
  },
  { id: "3", nome: "Maria Souza", status: "INADIMPLENTE", dono: "Revenda", canal: "WhatsApp" },
];

const COLUMNS: ResponsiveColumn<SampleRow>[] = [
  { key: "nome", header: "Cliente", cell: (row) => row.nome, primary: true },
  { key: "status", header: "Status", cell: (row) => <ClientStatusBadge status={row.status} /> },
  { key: "dono", header: "Dono", cell: (row) => row.dono },
  { key: "canal", header: "Canal", cell: (row) => row.canal },
];

const SWATCHES: Array<[string, string]> = [
  ["primary", "bg-primary"],
  ["success", "bg-success"],
  ["warning", "bg-warning"],
  ["destructive", "bg-destructive"],
  ["info", "bg-info"],
  ["muted", "bg-muted"],
  ["accent", "bg-accent"],
  ["card", "bg-card"],
];

function Doc({
  id,
  title,
  usage,
  children,
}: {
  id: string;
  title: string;
  usage: string;
  children: ReactNode;
}) {
  return (
    <GlassCard as="section" className="space-y-4 p-5" aria-labelledby={`ds-${id}`}>
      <div>
        <h2 id={`ds-${id}`} className="text-lg font-semibold">
          {title}
        </h2>
        <p className="mt-1 text-sm leading-6 text-muted-foreground">{usage}</p>
      </div>
      <div className="space-y-4">{children}</div>
    </GlassCard>
  );
}

function Code({ children }: { children: string }) {
  return (
    <pre className="eva-chip-surface overflow-x-auto rounded-xl p-3 text-xs leading-5">
      <code>{children}</code>
    </pre>
  );
}

/**
 * Catálogo interno do design system v11. Só a Diretoria (dono confirmado pelo
 * servidor) abre. Cada bloco mostra o componente funcionando e o código de uso.
 */
export default function DesignSystemV11Page() {
  const runtime = useEvaV11Runtime();
  const owner = runtime.data?.ownerCLevel === true;
  const [filters, setFilters] = useState<FilterBarValue>(FILTER_BAR_DEFAULT);
  const [page, setPage] = useState(1);
  const [confirmed, setConfirmed] = useState(false);
  const [sheetOpen, setSheetOpen] = useState(false);

  if (!runtime.isLoading && !owner) {
    return (
      <div className="space-y-6 pb-10">
        <DirectoriaPageHeader
          title="Design system v11"
          description="Este catálogo é interno e só a Diretoria pode abrir."
        />
      </div>
    );
  }

  return (
    <div className="space-y-6 pb-10">
      <DirectoriaPageHeader
        eyebrow="Sistema EVA · Diretoria"
        title="Design system v11"
        description="Tokens e componentes padrão das telas da Diretoria. Use estes blocos em vez de criar estilo novo; o CI barra cor solta em tela nova."
      />

      <Tabs defaultValue="geral" className="space-y-6">
        <TabsList>
          <TabsTrigger value="geral">Geral</TabsTrigger>
          <TabsTrigger value="vendedor">Modo vendedor</TabsTrigger>
        </TabsList>
        <TabsContent value="geral" className="space-y-6">
          <Doc
            id="tokens"
            title="Tokens"
            usage="Cores, espaçamento, tipografia, raios e sombras ficam em src/styles.css. Os temas claro e escuro trocam só os valores; nunca escreva cor direto na tela."
          >
            <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
              {SWATCHES.map(([name, swatch]) => (
                <div key={name} className="space-y-1.5">
                  <div className={`h-10 rounded-xl border border-border ${swatch}`} />
                  <p className="text-xs text-muted-foreground">
                    <code>{name}</code>
                  </p>
                </div>
              ))}
            </div>
            <Code>{`className="bg-primary text-primary-foreground"   // cor semântica\nclassName="eva-tone-success"                     // tom de aviso\nclassName="eva-status-pagante"                   // status do cliente`}</Code>
          </Doc>

          <Doc
            id="status"
            title="Selo de status do cliente"
            usage="Os 7 status do contrato (função eva_client_status). Valor vazio ou desconhecido vira “Sem status”."
          >
            <div className="flex flex-wrap gap-2">
              {CLIENT_STATUSES.map((status) => (
                <ClientStatusBadge key={status} status={status} />
              ))}
              <ClientStatusBadge status={null} />
            </div>
            <Code>{`<ClientStatusBadge status={cliente.status} />`}</Code>
          </Doc>

          <Doc
            id="cabecalho-kpi"
            title="Cabeçalho de página e cartão de indicador (KPI)"
            usage="Toda tela da Diretoria começa com DirectoriaPageHeader. Os KPIs ficam numa KpiGrid: 1 coluna no celular, 2 no tablet, 4 no desktop."
          >
            <KpiGrid>
              <KpiCard
                label="Clientes ativos"
                value="1.284"
                helper="Todos os status ativos"
                icon={Users}
                tone="info"
              />
              <KpiCard
                label="Receita do mês"
                value="R$ 48.200"
                icon={Wallet}
                tone="success"
                delta="+8%"
              />
              <KpiCard
                label="Filas paradas"
                value="0"
                helper="Nenhuma agora"
                icon={Activity}
                tone="neutral"
              />
            </KpiGrid>
            <Code>{`<DirectoriaPageHeader title="Saúde dos sistemas" description="..." actions={<Button>Atualizar</Button>} />\n<KpiGrid><KpiCard label="Clientes" value={12} icon={Users} /></KpiGrid>`}</Code>
          </Doc>

          <Doc
            id="tabela"
            title="Tabela que vira lista de cartões"
            usage="Defina as colunas uma vez. Em 1440px aparece a tabela; em 375px, um cartão por linha, com a coluna primary como título."
          >
            <ResponsiveTable
              caption="Clientes de exemplo"
              columns={COLUMNS}
              rows={SAMPLE}
              getRowKey={(row) => row.id}
            />
            <Code>{`<ResponsiveTable caption="Clientes" columns={columns} rows={rows} getRowKey={(r) => r.id} />`}</Code>
          </Doc>

          <Doc
            id="filtros"
            title="Barra de filtros padrão"
            usage="Empresa/produto, período, canal, dono e status. O estado fica na tela; use hide para esconder o que a tela não usa."
          >
            <FilterBar
              value={filters}
              onChange={setFilters}
              empresaOptions={[{ value: "mobimedical", label: "MobiMedical" }]}
              donoOptions={[
                { value: "EVA_INTERNO", label: "Eva interno" },
                { value: "VENDEDOR", label: "Vendedor" },
              ]}
            />
            <Code>{`const [filtros, setFiltros] = useState(FILTER_BAR_DEFAULT);\n<FilterBar value={filtros} onChange={setFiltros} empresaOptions={empresas} donoOptions={donos} />`}</Code>
          </Doc>

          <Doc
            id="estados"
            title="Estados de carregando, vazio e erro"
            usage="Mensagens sempre em português. O erro técnico em inglês nunca aparece; compact serve para avisos dentro de uma seção."
          >
            <LoadingState rows={2} />
            <EmptyDataState description="Nenhum cliente neste período. Mude o período ou limpe os filtros." />
            <ErrorDataState compact message="falha de exemplo" onRetry={() => undefined} />
            <Code>{`{query.isLoading ? <LoadingState /> : query.isError ? <ErrorDataState compact onRetry={() => query.refetch()} /> : ...}`}</Code>
          </Doc>

          <Doc
            id="confirmacao"
            title="Confirmação de ação"
            usage="Para ações que mudam dado ou têm efeito fora da Eva. O botão repete o verbo; destructive marca ação de risco."
          >
            <div className="flex flex-wrap items-center gap-3">
              <ConfirmAction
                trigger={<Button variant="outline">Suspender cliente</Button>}
                title="Suspender este cliente?"
                description="O acesso é cortado na LSX e o cliente segue na recuperação de cobrança."
                confirmLabel="Suspender cliente"
                destructive
                onConfirm={() => setConfirmed(true)}
              />
              {confirmed ? (
                <p role="status" className="text-sm text-muted-foreground">
                  Exemplo confirmado. Nada foi alterado.
                </p>
              ) : null}
            </div>
            <Code>{`<ConfirmAction trigger={<Button>Suspender</Button>} title="..." description="..." confirmLabel="Suspender cliente" destructive onConfirm={suspender} />`}</Code>
          </Doc>

          <Doc
            id="paginacao"
            title="Paginação"
            usage="Resumo “a–b de total” e botões de 44px para o toque. pageRange calcula os limites."
          >
            <Pagination page={page} pageSize={10} total={47} onPageChange={setPage} />
            <Code>{`<Pagination page={page} pageSize={20} total={total} onPageChange={setPage} />`}</Code>
          </Doc>
        </TabsContent>

        <TabsContent value="vendedor" className="space-y-6">
          <Doc
            id="vender-tokens"
            title="Tokens do modo vendedor"
            usage="Superfície plana, uma cor de ação e três cores de produto que só servem de marcador. Valem só nas telas do modo vendedor; regras completas em docs/vender/DESIGN-V1.md."
          >
            <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
              {[...VENDER_TOKENS, ...VENDER_EXTRA_TOKENS].map((token) => (
                <div key={token} className="space-y-1.5">
                  <div
                    className="h-10 rounded-xl border border-border"
                    style={{ background: `var(${token})` }}
                  />
                  <p className="text-xs text-muted-foreground">
                    <code>{token}</code>
                  </p>
                </div>
              ))}
            </div>
          </Doc>
          <Doc
            id="vender-shell"
            title="Casca do vendedor"
            usage="Vive dentro da casca da Eva (sidebar, cabeçalho e barra inferior são os da Eva). Faixa com o nome da tela; no desktop, Nova venda e Buscar (Ctrl+K); no celular, Nova venda flutua acima da barra inferior. Alvos de toque de 44px."
          >
            <MemoryRouter initialEntries={["/vender"]}>
              <VenderWorkspaceShell title="Hoje" contained onNewSale={() => undefined}>
                <p className="text-sm text-muted-foreground">Conteúdo da tela.</p>
              </VenderWorkspaceShell>
            </MemoryRouter>
            <Code>{`<VenderWorkspaceShell title="Hoje">{page}</VenderWorkspaceShell>
<VenderWorkspaceShell title="Atendimento" fullHeight>{cockpit}</VenderWorkspaceShell>`}</Code>
          </Doc>
          <Doc
            id="vender-sheet"
            title="Folha de baixo"
            usage="Sobe do pé da tela no celular e vira diálogo centralizado no desktop."
          >
            <Button variant="outline" onClick={() => setSheetOpen(true)}>
              Abrir exemplo
            </Button>
            <BottomSheet
              open={sheetOpen}
              onOpenChange={setSheetOpen}
              title="Exemplo de folha"
              description="Conteúdo de apoio, sem sair da tela."
              footer={<Button onClick={() => setSheetOpen(false)}>Entendi</Button>}
            >
              <p className="text-sm text-muted-foreground">Nada é alterado aqui.</p>
            </BottomSheet>
            <Code>{`<BottomSheet open={open} onOpenChange={setOpen} title="..." footer={<Button>Salvar</Button>}>...</BottomSheet>`}</Code>
          </Doc>
        </TabsContent>
      </Tabs>
    </div>
  );
}
