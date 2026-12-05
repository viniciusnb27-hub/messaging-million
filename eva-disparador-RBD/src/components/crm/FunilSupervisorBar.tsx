import { useQuery } from "@tanstack/react-query";
import { Target, TimerReset } from "lucide-react";
import { Button } from "@/components/ui/button";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { formatCents } from "@/lib/eva/seller-sale";
import { metaDaFranquiaCents, percentualDaMeta } from "@/lib/eva/franquia-telas";
import { fetchTeamRanking } from "@/lib/eva/seller-tools-client";

const TODOS = "__todos__";

/**
 * Barra do supervisor no funil (flag eva.crm_funil_por_papel): filtro por vendedor, "Sem resposta
 * do vendedor" (prazo da etapa vencido, para redistribuir) e a meta da equipe com o desempenho de
 * cada um. Só leitura; a meta vem de `eva_team_ranking` (flag eva.equipe_ranking_meta).
 */
export function FunilSupervisorBar({
  empresaId,
  sellerId,
  onSellerChange,
  semResposta,
  semRespostaTotal,
  onToggleSemResposta,
}: {
  empresaId: string | undefined;
  sellerId: string | null;
  onSellerChange: (sellerId: string | null) => void;
  semResposta: boolean;
  semRespostaTotal: number;
  onToggleSemResposta: () => void;
}) {
  const ranking = useQuery({
    queryKey: ["crm-funil-papel-ranking", empresaId],
    enabled: Boolean(empresaId),
    staleTime: 60_000,
    retry: false,
    queryFn: () => fetchTeamRanking(empresaId as string),
  });
  const itens = ranking.data?.enabled ? ranking.data.items : [];
  const padrao = ranking.data?.defaultGoalCents;
  const meta = metaDaFranquiaCents(
    itens.map((item) => ({
      metaDefinidaCents: item.goalSource === "vendedor" ? item.goalCents : null,
    })),
    padrao,
  );
  const realizado = itens.reduce((total, item) => total + item.receivedCents, 0);
  const percentual = percentualDaMeta(realizado, meta);

  return (
    <div className="space-y-3" data-testid="crm-funil-supervisor">
      <div className="flex flex-wrap items-center gap-2">
        {itens.length > 0 ? (
          <Select
            value={sellerId ?? TODOS}
            onValueChange={(value) => onSellerChange(value === TODOS ? null : value)}
          >
            <SelectTrigger className="h-9 w-full sm:w-64" aria-label="Filtrar por vendedor">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              <SelectItem value={TODOS}>Todos os vendedores</SelectItem>
              {itens.map((item) => (
                <SelectItem key={item.userId} value={item.userId}>
                  {item.name}
                  {item.isMe ? " (você)" : ""}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        ) : null}
        <Button
          type="button"
          size="sm"
          variant={semResposta ? "default" : "outline"}
          aria-pressed={semResposta}
          className="h-9 rounded-full"
          data-testid="crm-filtro-sem-resposta"
          onClick={onToggleSemResposta}
        >
          <TimerReset className="mr-1.5 h-4 w-4" aria-hidden="true" />
          Sem resposta do vendedor ({semRespostaTotal})
        </Button>
      </div>
      {itens.length > 0 ? (
        <section
          className="space-y-2 rounded-lg border bg-card p-3 text-sm"
          aria-label="Meta da equipe"
          data-testid="crm-meta-equipe"
        >
          <p className="flex flex-wrap items-center gap-2 font-medium">
            <Target className="h-4 w-4 text-primary" aria-hidden="true" />
            Meta da equipe no mês: {formatCents(realizado)} de {formatCents(meta)}
            {percentual !== null ? ` (${percentual}%)` : ""}
          </p>
          <ul className="grid gap-1 sm:grid-cols-2 lg:grid-cols-3">
            {itens.map((item) => (
              <li
                key={item.userId}
                className="flex items-center justify-between gap-2 rounded-md bg-muted/50 px-2 py-1 text-xs"
              >
                <span className="truncate">{item.name}</span>
                <span className="shrink-0 font-semibold tabular-nums">
                  {formatCents(item.receivedCents)} / {formatCents(item.goalCents)}
                  {item.attainmentPercent !== null ? ` · ${item.attainmentPercent}%` : ""}
                </span>
              </li>
            ))}
          </ul>
        </section>
      ) : null}
    </div>
  );
}
