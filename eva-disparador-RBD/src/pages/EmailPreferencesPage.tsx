import { useState } from "react";
import { Link, useSearchParams } from "react-router-dom";
import { CheckCircle2, MailWarning, ShieldCheck } from "lucide-react";
import { toast } from "sonner";
import { Button } from "@/components/ui/button";
import { GlassCard, StatusBadge } from "@/components/eva";
import { supabase } from "@/integrations/supabase/client";

const stateCopy: Record<
  string,
  { title: string; description: string; tone: "success" | "warning" | "danger" }
> = {
  unsubscribed: {
    title: "Preferência atualizada",
    description: "Você não receberá mais mensagens de marketing deste remetente.",
    tone: "success",
  },
  invalid: {
    title: "Link indisponível",
    description: "Este link pode ter expirado, já ter sido utilizado ou não ser reconhecido.",
    tone: "warning",
  },
  error: {
    title: "Não foi possível atualizar agora",
    description: "Tente novamente mais tarde ou entre em contato com o remetente.",
    tone: "danger",
  },
};

export default function EmailPreferencesPage() {
  const [searchParams] = useSearchParams();
  const token = searchParams.get("token")?.trim() ?? "";
  const [status, setStatus] = useState(
    searchParams.get("status") ?? (token ? "confirm" : "invalid"),
  );
  const [submitting, setSubmitting] = useState(false);
  const state =
    status === "confirm"
      ? {
          title: "Confirmar descadastro",
          description: "Confirme para não receber mais mensagens de marketing deste remetente.",
          tone: "warning" as const,
        }
      : (stateCopy[status] ?? stateCopy.invalid);
  const Icon = state.tone === "success" ? CheckCircle2 : MailWarning;

  const unsubscribe = async () => {
    if (!/^[0-9a-f]{64}$/i.test(token)) {
      setStatus("invalid");
      return;
    }
    setSubmitting(true);
    try {
      const { error } = await supabase.functions.invoke("email-unsubscribe", {
        body: { token },
      });
      if (error) throw error;
      setStatus("unsubscribed");
    } catch (error) {
      console.error("[email-preferences] unsubscribe failed", error);
      toast.error("Não foi possível atualizar sua preferência agora.");
      setStatus("error");
    } finally {
      setSubmitting(false);
    }
  };

  return (
    <main className="eva-page-shell flex min-h-screen items-center justify-center p-5">
      <GlassCard className="w-full max-w-xl p-7 sm:p-10">
        <StatusBadge tone={state.tone} icon={<Icon className="size-3.5" />}>
          Preferências de e-mail
        </StatusBadge>
        <div className="mt-6 flex size-14 items-center justify-center rounded-2xl border border-primary/20 bg-primary/10 text-primary">
          <ShieldCheck className="size-7" />
        </div>
        <h1 className="mt-5 text-3xl font-semibold tracking-tight text-foreground">
          {state.title}
        </h1>
        <p className="mt-3 text-sm leading-6 text-muted-foreground">{state.description}</p>
        <p className="mt-6 text-xs leading-5 text-muted-foreground">
          Esta ação é aplicada somente a comunicações de marketing. Mensagens essenciais ou
          transacionais seguem as bases legais aplicáveis.
        </p>
        <div className="mt-7 flex flex-wrap gap-3">
          {status === "confirm" ? (
            <Button onClick={unsubscribe} disabled={submitting}>
              {submitting ? "Atualizando..." : "Confirmar descadastro"}
            </Button>
          ) : null}
          <Button asChild variant={status === "confirm" ? "outline" : "default"}>
            <Link to="/">Ir para EVA</Link>
          </Button>
        </div>
      </GlassCard>
    </main>
  );
}
