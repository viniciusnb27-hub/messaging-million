import { useEffect, useState } from "react";
import { Navigate, useSearchParams } from "react-router-dom";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import { supabase } from "@/integrations/supabase/client";
import { useAuth } from "@/hooks/useAuth";
import { toast } from "sonner";
import { PageHeader } from "@/components/eva";
import { ReleaseDiagnostics } from "@/components/eva/ReleaseDiagnostics";
import { useUserRole } from "@/hooks/useUserRole";
import { describeError } from "@/lib/eva/conversation-errors";
import { SellerBankCard } from "@/components/eva/bank/SellerBankCard";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { FLAG_BANK_PAYOUTS } from "@/lib/eva/bank";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";

export const PASSWORD_MIN_LENGTH = 8;

/** Valida a troca de senha na tela (o servidor valida de novo). Devolve o aviso ou null. */
export function passwordProblem(next: string, confirm: string): string | null {
  if (next.length < PASSWORD_MIN_LENGTH) {
    return `A senha nova precisa ter pelo menos ${PASSWORD_MIN_LENGTH} caracteres.`;
  }
  if (next !== confirm) return "A confirmação não é igual à senha nova.";
  return null;
}

/**
 * Perfil: nome, e-mail, troca de senha e chave Pix (flag eva.bank_payouts). Abre pelo avatar do topo.
 * A Blacklist foi para Sistema EVA (/sistema/blacklist) e a aba Plano saiu (sobra de
 * desenvolvimento). Links antigos (?aba=blacklist) levam ao novo lugar.
 */
export default function SettingsPage() {
  const runtime = useEvaV11Runtime();
  const { user } = useAuth();
  const { isCLevel } = useUserRole();
  const [params] = useSearchParams();
  const [name, setName] = useState("");
  const [newPassword, setNewPassword] = useState("");
  const [confirmPassword, setConfirmPassword] = useState("");
  const [changing, setChanging] = useState(false);

  useEffect(() => {
    if (!user) return;
    supabase
      .from("profiles")
      .select("name")
      .eq("id", user.id)
      .single()
      .then(({ data }) => setName(data?.name || ""));
  }, [user]);

  if (params.get("aba") === "blacklist") return <Navigate to="/sistema/blacklist" replace />;

  const handleSave = async () => {
    if (!user) return;
    const { error } = await supabase.from("profiles").update({ name }).eq("id", user.id);
    if (error) toast.error(describeError(error, "Não foi possível concluir. Tente de novo."));
    else toast.success("Perfil atualizado!");
  };

  const handlePassword = async () => {
    const problem = passwordProblem(newPassword, confirmPassword);
    if (problem) {
      toast.error(problem);
      return;
    }
    setChanging(true);
    const { error } = await supabase.auth.updateUser({ password: newPassword });
    setChanging(false);
    if (error) {
      toast.error(describeError(error, "Não foi possível trocar a senha. Tente de novo."));
      return;
    }
    setNewPassword("");
    setConfirmPassword("");
    toast.success("Senha alterada.");
  };

  return (
    <div className="mx-auto max-w-3xl space-y-6">
      <PageHeader
        eyebrow="Minha conta"
        title="Perfil"
        description="Seu nome, seu e-mail e a troca de senha."
      />

      <Card>
        <CardHeader>
          <CardTitle>Dados</CardTitle>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="profile-name">Nome</Label>
            <Input id="profile-name" value={name} onChange={(e) => setName(e.target.value)} />
          </div>
          <div className="space-y-2">
            <Label htmlFor="profile-email">E-mail</Label>
            <Input id="profile-email" value={user?.email || ""} disabled />
          </div>
          <Button onClick={handleSave}>Salvar</Button>
        </CardContent>
      </Card>

      <Card>
        <CardHeader>
          <CardTitle>Trocar senha</CardTitle>
        </CardHeader>
        <CardContent className="space-y-4">
          <div className="space-y-2">
            <Label htmlFor="profile-new-password">Senha nova</Label>
            <Input
              id="profile-new-password"
              type="password"
              autoComplete="new-password"
              value={newPassword}
              onChange={(e) => setNewPassword(e.target.value)}
            />
          </div>
          <div className="space-y-2">
            <Label htmlFor="profile-confirm-password">Repita a senha nova</Label>
            <Input
              id="profile-confirm-password"
              type="password"
              autoComplete="new-password"
              value={confirmPassword}
              onChange={(e) => setConfirmPassword(e.target.value)}
            />
          </div>
          <Button onClick={handlePassword} disabled={changing || !newPassword}>
            {changing ? "Trocando…" : "Trocar senha"}
          </Button>
        </CardContent>
      </Card>

      {hasEvaV11Flag(runtime.data, FLAG_BANK_PAYOUTS) ? <SellerBankCard /> : null}

      {isCLevel ? <ReleaseDiagnostics /> : null}
    </div>
  );
}
