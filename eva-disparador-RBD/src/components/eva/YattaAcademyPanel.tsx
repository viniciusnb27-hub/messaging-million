import { useState } from "react";
import { ExternalLink, GraduationCap } from "lucide-react";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import {
  academyOpenErrorMessage,
  academyRowsForViewer,
  academySellerLabel,
  openYattaAcademy,
  useYattaAcademyProgress,
  yattaAcademyTrilhaLabel,
  type YattaAcademySeller,
} from "@/lib/eva/yatta-academy";

function formatDate(value: string | null) {
  if (!value) return "Sem atividade";
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? "Sem atividade" : date.toLocaleDateString("pt-BR");
}

function SellerStatus({ seller }: { seller: YattaAcademySeller }) {
  if (!seller.enrolled) return <StatusBadge>Não matriculado</StatusBadge>;
  if (seller.approved) return <StatusBadge tone="success">Aprovado</StatusBadge>;
  return <StatusBadge tone="warning">Em treinamento</StatusBadge>;
}

/**
 * Academy (produto ACADEMY) dentro da EVA. mode "self": o vendedor vê o próprio progresso.
 * mode "team": gestão e EVA Flow veem a equipe. Quem pode ver o quê é decidido
 * pela RPC; a tela só mostra o que vier.
 */
export function YattaAcademyPanel({
  empresaId,
  mode,
  viewerUserId = null,
  viewerIsSeller = false,
  viewerName = null,
}: {
  empresaId: string | null | undefined;
  mode: "self" | "team";
  /** Quem está vendo: "Você" só na linha dele. */
  viewerUserId?: string | null;
  /** Papel ativo vendedor: só a própria linha e o texto simples de erro. */
  viewerIsSeller?: boolean;
  /** Nome do perfil, reserva quando a RPC não devolve o nome. */
  viewerName?: string | null;
}) {
  const progress = useYattaAcademyProgress(empresaId);
  const sellers = academyRowsForViewer(progress.data ?? [], {
    userId: viewerUserId,
    vendedor: viewerIsSeller,
  });

  return (
    <GlassCard className="space-y-4 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div className="flex items-center gap-2">
          <GraduationCap className="size-5 text-primary" />
          <h2 className="font-semibold">
            {mode === "team" ? "Academy: progresso da equipe" : "Seu progresso no Academy"}
          </h2>
        </div>
      </div>
      {progress.isLoading ? (
        <p className="text-sm text-muted-foreground">Carregando progresso...</p>
      ) : progress.error ? (
        <p className="text-sm text-muted-foreground">
          Não foi possível carregar o progresso do Academy agora.
        </p>
      ) : sellers.length === 0 ? (
        <p className="text-sm text-muted-foreground">Ninguém da equipe no Academy ainda.</p>
      ) : (
        <ul className="divide-y divide-border/60">
          {sellers.map((seller) => (
            <li key={seller.userId} className="flex flex-wrap items-center gap-3 py-3 text-sm">
              <span className="min-w-40 font-medium">
                {academySellerLabel(seller, { userId: viewerUserId, profileName: viewerName })}
              </span>
              <SellerStatus seller={seller} />
              {seller.enrolled ? (
                <span className="text-muted-foreground">
                  Nota {seller.score ?? 0} · Nível {seller.level ?? 0}
                </span>
              ) : null}
              {seller.trilhas.map((trilha) => (
                <span key={trilha.trilha} className="text-muted-foreground">
                  {yattaAcademyTrilhaLabel(trilha.trilha)}: {trilha.completed}/{trilha.total}{" "}
                  módulos
                </span>
              ))}
              <span className="ml-auto text-xs text-muted-foreground">
                {formatDate(seller.lastActivityAt)}
              </span>
            </li>
          ))}
        </ul>
      )}
    </GlassCard>
  );
}

/** Cartão "Entrar no Academy": login único pela EVA, o app abre já logado. */
export function YattaAcademyEntryCard({
  empresaId,
  viewerIsSeller = false,
}: {
  empresaId?: string | null;
  viewerIsSeller?: boolean;
}) {
  const [opening, setOpening] = useState(false);
  const [openError, setOpenError] = useState<string | null>(null);

  async function open() {
    setOpening(true);
    setOpenError(null);
    try {
      await openYattaAcademy(empresaId);
    } catch (failure) {
      setOpenError(failure instanceof Error ? failure.message : "yatta_academy_sso_unavailable");
      setOpening(false);
    }
  }

  return (
    <GlassCard className="space-y-3 p-5">
      <div className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <div className="flex items-center gap-2">
            <GraduationCap className="size-5 text-primary" />
            <h2 className="font-semibold">Academy</h2>
          </div>
          <p className="mt-1 max-w-xl text-sm text-muted-foreground">
            Cursos, aulas, quizzes e simulações em um só lugar. Você entra com o mesmo login da EVA,
            sem criar outra conta.
          </p>
        </div>
        <Button type="button" onClick={open} disabled={opening}>
          <ExternalLink className="size-4" />
          {opening ? "Abrindo..." : "Entrar no Academy"}
        </Button>
      </div>
      {openError ? (
        <p role="alert" className="text-sm text-destructive">
          {academyOpenErrorMessage(openError, viewerIsSeller)}
        </p>
      ) : null}
    </GlassCard>
  );
}
