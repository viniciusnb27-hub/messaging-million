import { useLocation, Link } from "react-router-dom";
import { ErrorState, GlassCard, StatusBadge } from "@/components/eva";

const NotFound = () => {
  const location = useLocation();

  return (
    <div className="flex min-h-svh items-center justify-center px-4 py-8">
      <div className="w-full max-w-4xl space-y-4">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <StatusBadge tone="danger">404</StatusBadge>
          <StatusBadge tone="info">pt-BR</StatusBadge>
        </div>
        <ErrorState
          code="404"
          title="Página não encontrada"
          description="O endereço solicitado não existe nesta versão da EVA. Se você esperava ver um painel, volte ao início e siga pela navegação principal."
          actions={[{ label: "Voltar ao início", href: "/" }]}
        />
        <GlassCard className="p-4 sm:p-5">
          <p className="text-sm leading-6 text-muted-foreground">
            Caminho solicitado: <span className="text-foreground">{location.pathname}</span>
          </p>
          <div className="mt-4 flex flex-wrap gap-2">
            <Link
              to="/login"
              className="inline-flex items-center justify-center rounded-[1rem] border border-white/10 bg-white/[0.04] px-4 py-2 text-sm font-medium text-foreground transition hover:bg-white/[0.08]"
            >
              Ir para o login
            </Link>
            <Link
              to="/dashboard"
              className="inline-flex items-center justify-center rounded-[1rem] border border-white/10 bg-white/[0.04] px-4 py-2 text-sm font-medium text-foreground transition hover:bg-white/[0.08]"
            >
              Abrir painel
            </Link>
          </div>
        </GlassCard>
      </div>
    </div>
  );
};

export default NotFound;
