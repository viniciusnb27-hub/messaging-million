import { useEffect, useState } from "react";
import { useNavigate } from "react-router-dom";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { BrandMark, GlassCard, StatusBadge, SurfaceHint } from "@/components/eva";
import { evaBrandAssets } from "@/components/eva/assets";
import { supabase } from "@/integrations/supabase/client";
import { describeError } from "@/lib/eva/conversation-errors";

export default function ResetPassword() {
  const [password, setPassword] = useState("");
  const [loading, setLoading] = useState(false);
  const [recoveryReady, setRecoveryReady] = useState(false);
  const navigate = useNavigate();

  useEffect(() => {
    const authLinkType = new URLSearchParams(
      `${window.location.search.replace(/^\?/, "")}&${window.location.hash.replace(/^#/, "")}`,
    ).get("type");
    const {
      data: { subscription },
    } = supabase.auth.onAuthStateChange((event, session) => {
      if (
        session &&
        (event === "PASSWORD_RECOVERY" || (event === "SIGNED_IN" && authLinkType === "invite"))
      ) {
        setRecoveryReady(true);
      }
    });
    // O app entra com o link antes desta tela (carregada sob demanda) existir: o evento
    // PASSWORD_RECOVERY já passou e o formulário ficava travado mesmo com o link válido.
    // A sessão que o link abriu é o que o formulário precisa; sem ela, nada é liberado.
    let desmontada = false;
    void supabase.auth.getSession().then(({ data }) => {
      if (!desmontada && data.session) setRecoveryReady(true);
    });
    return () => {
      desmontada = true;
      subscription.unsubscribe();
    };
  }, []);

  const handleSubmit = async (e: React.FormEvent) => {
    e.preventDefault();
    if (!recoveryReady) {
      toast.error("Abra novamente o link seguro enviado para concluir a criação da senha.");
      return;
    }
    setLoading(true);

    const { error } = await supabase.auth.updateUser({ password });
    if (error) toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
    else {
      toast.success("Senha atualizada.");
      navigate("/cliente/saude", { replace: true });
    }

    setLoading(false);
  };

  return (
    <div className="grid min-h-svh bg-background lg:grid-cols-[0.94fr_1.06fr]">
      <section className="eva-dark-panel hidden border-r border-white/10 bg-[#07111d] p-10 text-sidebar-foreground lg:flex lg:flex-col lg:justify-between xl:p-14">
        <div className="space-y-7">
          <BrandMark subtitle="Redefinição protegida de senha" />
          <div className="space-y-4">
            <StatusBadge tone="warning">Recuperação ativa</StatusBadge>
            <h1 className="text-balance text-5xl font-semibold leading-[1.04] tracking-tight">
              Crie uma nova senha e retome a operação sem atrito.
            </h1>
            <p className="max-w-xl text-lg leading-7 text-sidebar-foreground/68">
              Use uma credencial forte. A sessão será atualizada ao final para manter o painel
              consistente e protegido.
            </p>
          </div>
          <div className="grid gap-3 sm:grid-cols-2">
            <SurfaceHint
              title="Sessão revalidada"
              description="Após a troca, a conta volta para o fluxo normal de acesso."
            />
            <SurfaceHint
              title="Marca oficial"
              description="A identidade visual desta etapa usa os assets fornecidos pela operação."
            />
          </div>
        </div>
        <div className="flex flex-wrap gap-3 text-sm text-sidebar-foreground/60">
          <span className="rounded-full border border-white/10 bg-white/[0.04] px-3 py-1.5">
            pt-BR
          </span>
          <span className="rounded-full border border-white/10 bg-white/[0.04] px-3 py-1.5">
            Tema claro
          </span>
        </div>
      </section>

      <section className="flex items-center justify-center p-4 sm:p-6 md:p-10">
        <GlassCard className="w-full max-w-lg p-5 sm:p-7">
          <div className="space-y-6">
            <div className="flex items-start justify-between gap-4">
              <BrandMark compact subtitle="Nova senha" />
              <StatusBadge tone="info">
                <img src={evaBrandAssets.approvedWhite} alt="" className="size-3.5" />
                Segurança
              </StatusBadge>
            </div>

            <div className="space-y-2">
              <h2 className="text-2xl font-semibold tracking-tight text-foreground">Nova senha</h2>
              <p className="text-sm leading-6 text-muted-foreground">
                Defina sua senha para concluir o primeiro acesso ou a recuperação da conta.
              </p>
            </div>

            {!recoveryReady ? (
              <p
                role="alert"
                className="rounded-md border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm"
              >
                Abra o link seguro recebido no seu e-mail para habilitar a criação da senha.
              </p>
            ) : null}

            <form onSubmit={handleSubmit} className="space-y-4">
              <div className="space-y-2">
                <Label htmlFor="password">Nova senha</Label>
                <Input
                  id="password"
                  type="password"
                  value={password}
                  onChange={(e) => setPassword(e.target.value)}
                  required
                  minLength={12}
                  autoComplete="new-password"
                  placeholder="••••••••"
                />
              </div>

              <Button type="submit" className="w-full" disabled={loading || !recoveryReady}>
                {loading ? "Atualizando..." : "Atualizar senha"}
              </Button>
            </form>

            <div className="rounded-[1.1rem] border border-white/10 bg-white/[0.03] p-4">
              <p className="text-xs uppercase tracking-[0.2em] text-muted-foreground">Checklist</p>
              <div className="mt-3 grid gap-3 sm:grid-cols-2">
                <div className="rounded-[1rem] border border-white/10 bg-white/[0.035] p-3">
                  <p className="text-sm font-medium text-foreground">Mínimo de 6 caracteres</p>
                </div>
                <div className="rounded-[1rem] border border-white/10 bg-white/[0.035] p-3">
                  <p className="text-sm font-medium text-foreground">
                    Retorno automático ao painel
                  </p>
                </div>
              </div>
            </div>
          </div>
        </GlassCard>
      </section>
    </div>
  );
}
