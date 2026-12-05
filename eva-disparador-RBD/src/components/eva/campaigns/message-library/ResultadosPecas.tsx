import { GlassCard, ResponsiveDataView, StatusBadge } from "@/components/eva";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  formatarNumero,
  formatarPct,
  formatarPeso,
  taxaPct,
  type PecaRow,
} from "@/lib/eva/campaigns/message-library";

function Dado({ rotulo, valor }: { rotulo: string; valor: string }) {
  return (
    <div className="min-w-0">
      <dt className="text-xs text-muted-foreground">{rotulo}</dt>
      <dd className="text-foreground">{valor}</dd>
    </div>
  );
}

function respostas(peca: PecaRow): string {
  return `${formatarNumero(peca.respostas)} (${formatarPct(taxaPct(peca.respostas, peca.enviados))})`;
}

/** Resultados de cada versão: tabela no computador, cartões no celular. */
export function ResultadosPecas({
  pecas,
  vencedoras,
}: {
  pecas: PecaRow[];
  vencedoras: Set<string>;
}) {
  if (pecas.length === 0) return null;
  const tabela = (
    <GlassCard className="overflow-x-auto">
      <Table>
        <caption className="sr-only">Resultados de cada versão</caption>
        <TableHeader>
          <TableRow>
            <TableHead>Versão</TableHead>
            <TableHead className="text-right">Envios</TableHead>
            <TableHead className="text-right">Respostas</TableHead>
            <TableHead className="text-right">Vendas</TableHead>
            <TableHead className="text-right">SAIR</TableHead>
            <TableHead className="text-right">Bloqueios</TableHead>
            <TableHead className="text-right">Peso do aprendizado</TableHead>
          </TableRow>
        </TableHeader>
        <TableBody>
          {pecas.map((peca) => (
            <TableRow key={peca.id}>
              <TableCell className="max-w-xs space-y-1">
                <p className="line-clamp-2 break-words">{peca.texto}</p>
                {vencedoras.has(peca.id) ? <StatusBadge tone="info">Vencedora</StatusBadge> : null}
              </TableCell>
              <TableCell className="text-right">{formatarNumero(peca.enviados)}</TableCell>
              <TableCell className="text-right">{respostas(peca)}</TableCell>
              <TableCell className="text-right">{formatarNumero(peca.vendas)}</TableCell>
              <TableCell className="text-right">{formatarNumero(peca.sair)}</TableCell>
              <TableCell className="text-right">{formatarNumero(peca.bloqueios)}</TableCell>
              <TableCell className="text-right">{formatarPeso(peca.peso)}</TableCell>
            </TableRow>
          ))}
        </TableBody>
      </Table>
    </GlassCard>
  );
  const cartoes = (
    <ul className="space-y-3" aria-label="Resultados de cada versão">
      {pecas.map((peca) => (
        <li key={peca.id}>
          <GlassCard as="article" className="space-y-3 p-4">
            <p className="line-clamp-3 break-words text-sm font-medium">{peca.texto}</p>
            {vencedoras.has(peca.id) ? <StatusBadge tone="info">Vencedora</StatusBadge> : null}
            <dl className="grid grid-cols-2 gap-x-4 gap-y-2 text-sm">
              <Dado rotulo="Envios" valor={formatarNumero(peca.enviados)} />
              <Dado rotulo="Respostas" valor={respostas(peca)} />
              <Dado rotulo="Vendas" valor={formatarNumero(peca.vendas)} />
              <Dado rotulo="SAIR" valor={formatarNumero(peca.sair)} />
              <Dado rotulo="Bloqueios" valor={formatarNumero(peca.bloqueios)} />
              <Dado rotulo="Peso do aprendizado" valor={formatarPeso(peca.peso)} />
            </dl>
          </GlassCard>
        </li>
      ))}
    </ul>
  );
  return (
    <ResponsiveDataView
      title="Resultados por versão"
      description="Quantas vezes cada versão foi usada e o que aconteceu depois."
      table={tabela}
      cards={cartoes}
    />
  );
}
