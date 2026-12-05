import { useCallback, useEffect, useMemo, useState } from "react";
import { Lock, Plus, RefreshCw, Users } from "lucide-react";
import { supabase } from "@/integrations/supabase/client";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Switch } from "@/components/ui/switch";
import {
  GlassCard,
  EmptyState,
  PageHeader,
  ResponsiveDataView,
  StatusBadge,
} from "@/components/eva";
import { toast } from "sonner";
import { UserEmploymentLinkPanel } from "@/components/eva/users/UserEmploymentLinkPanel";
import { USERS_EMPLOYMENT_LINK_FLAG } from "@/lib/eva/users-employment-link";
import { useAvailableEmpresas } from "@/hooks/useAvailableEmpresas";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { describeError } from "@/lib/eva/conversation-errors";
import { hasEvaV11Capability, hasEvaV11Flag } from "@/lib/eva/v11/runtime";

type ManagedRole = "c_level" | "sales_manager" | "franchise_manager" | "supervisor" | "seller";
type ManagedUser = {
  id: string;
  name: string | null;
  email: string | null;
  active: boolean;
  created_at: string;
  roles: string[];
};

const roleLabel: Record<string, string> = {
  admin: "Super Admin",
  c_level: "Diretoria (EVA Flow)",
  sales_manager: "Gestor de vendas",
  franchise_manager: "Gestor de franquia",
  seller: "Vendedor",
  supervisor: "Supervisor",
  client: "Cliente",
  user: "Usuário",
  moderator: "Moderador",
};

export default function AdminUsersPage() {
  const [users, setUsers] = useState<ManagedUser[]>([]);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [open, setOpen] = useState(false);
  const [form, setForm] = useState({
    name: "",
    email: "",
    cpf: "",
    password: "",
    role: "seller" as ManagedRole,
  });

  const runtime = useEvaV11Runtime();
  // Dono com a flag eva.empresa_cliente_usuarios ligada escolhe a empresa (ex.: Celomar,
  // Cruzeiro). A Edge confere de novo (Super Admin ou org.manage na empresa escolhida).
  const canPickEmpresa =
    runtime.data?.ownerCLevel === true &&
    hasEvaV11Flag(runtime.data, "eva.empresa_cliente_usuarios");
  const { empresas: availableEmpresas } = useAvailableEmpresas();
  const [pickedEmpresaId, setPickedEmpresaId] = useState<string | null>(null);
  const empresaId =
    (canPickEmpresa && pickedEmpresaId && availableEmpresas.some((e) => e.id === pickedEmpresaId)
      ? pickedEmpresaId
      : null) ??
    runtime.data?.empresaId ??
    null;
  // Super Admin manages every company; anyone else with org.manage only the
  // users of the selected company (GES-01).
  const isSuperAdmin = Boolean(runtime.data?.roles.includes("admin"));
  // Quem não administra usuários não vê a tela nem dispara a listagem (o servidor também
  // recusa, mas o vendedor/supervisor recebia um erro de "falha").
  const canManageUsers = isSuperAdmin || hasEvaV11Capability(runtime.data, "org.manage");

  const employmentLinkOn = hasEvaV11Flag(runtime.data, USERS_EMPLOYMENT_LINK_FLAG);

  const invoke = useCallback(
    async <T,>(body: Record<string, unknown>): Promise<T> => {
      const { data, error } = await supabase.functions.invoke("admin-create-user", {
        body: { ...body, empresaId },
      });
      if (error) {
        // supabase-js hides the JSON body of non-2xx answers behind FunctionsHttpError.
        const context = (error as { context?: Response }).context;
        const payload =
          context && typeof context.json === "function"
            ? await context.json().catch(() => null)
            : null;
        const message =
          payload && typeof payload === "object" && "error" in payload
            ? String((payload as { error: unknown }).error)
            : "";
        throw new Error(message || "Não foi possível administrar os usuários.");
      }
      if (data?.error) throw new Error(String(data.error));
      return data as T;
    },
    [empresaId],
  );

  const loadUsers = useCallback(async () => {
    setLoading(true);
    try {
      const data = await invoke<{ users?: ManagedUser[] }>({ action: "list" });
      setUsers(data.users ?? []);
    } catch (error) {
      toast.error(describeError(error, "Falha ao carregar usuários"));
    } finally {
      setLoading(false);
    }
  }, [invoke]);

  useEffect(() => {
    // Wait for the selected company before the first list.
    if (runtime.isLoading || !canManageUsers) return;
    loadUsers();
  }, [loadUsers, runtime.isLoading, canManageUsers]);

  const createUser = async (event: React.FormEvent) => {
    event.preventDefault();
    setSaving(true);
    try {
      await invoke({ action: "create", ...form });
      toast.success("Usuário criado e email confirmado");
      setOpen(false);
      setForm({ name: "", email: "", cpf: "", password: "", role: "seller" });
      await loadUsers();
    } catch (error) {
      toast.error(describeError(error, "Falha ao criar usuário"));
    } finally {
      setSaving(false);
    }
  };

  const setActive = async (user: ManagedUser, active: boolean) => {
    try {
      await invoke({ action: "set-active", userId: user.id, active });
      setUsers((current) =>
        current.map((item) => (item.id === user.id ? { ...item, active } : item)),
      );
      toast.success(active ? "Usuário reativado" : "Usuário desativado");
    } catch (error) {
      toast.error(describeError(error, "Falha ao alterar status"));
    }
  };

  const setRole = async (user: ManagedUser, role: ManagedRole) => {
    try {
      await invoke({ action: "set-role", userId: user.id, role });
      setUsers((current) =>
        current.map((item) => (item.id === user.id ? { ...item, roles: [role] } : item)),
      );
      toast.success("Papel atualizado");
    } catch (error) {
      toast.error(describeError(error, "Falha ao alterar papel"));
    }
  };

  const currentCount = useMemo(() => users.filter((user) => user.active).length, [users]);

  const table = (
    <div className="min-w-0 overflow-x-auto">
      <table className="min-w-[860px] w-full">
        <thead>
          <tr className="border-b border-border text-left text-xs uppercase tracking-[0.2em] text-muted-foreground">
            <th className="py-3 pr-4 font-medium">Usuário</th>
            <th className="py-3 pr-4 font-medium">Papel</th>
            <th className="py-3 pr-4 font-medium">Status</th>
            <th className="py-3 pr-4 font-medium text-right">Acesso</th>
          </tr>
        </thead>
        <tbody>
          {users.map((user) => {
            const currentRole = user.roles.includes("admin")
              ? "admin"
              : user.roles.includes("supervisor")
                ? "supervisor"
                : user.roles.includes("seller")
                  ? "seller"
                  : (user.roles[0] ?? "user");
            return (
              <tr key={user.id} className="border-b border-border last:border-b-0">
                <td className="py-4 pr-4">
                  <p className="font-medium text-foreground">{user.name || "Sem nome"}</p>
                  <p className="mt-1 text-xs text-muted-foreground">{user.email || "Sem email"}</p>
                </td>
                <td className="py-4 pr-4">
                  {["seller", "supervisor"].includes(currentRole) ||
                  (currentRole === "admin" && isSuperAdmin) ? (
                    <Select
                      value={currentRole}
                      onValueChange={(value) => setRole(user, value as ManagedRole)}
                    >
                      <SelectTrigger className="w-40">
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {isSuperAdmin ? <SelectItem value="admin">Super Admin</SelectItem> : null}
                        <SelectItem value="seller">Vendedor</SelectItem>
                        <SelectItem value="supervisor">Supervisor</SelectItem>
                      </SelectContent>
                    </Select>
                  ) : (
                    <Badge variant="secondary">{roleLabel[currentRole] ?? currentRole}</Badge>
                  )}
                </td>
                <td className="py-4 pr-4">
                  <StatusBadge tone={user.active ? "success" : "neutral"}>
                    {user.active ? "Ativo" : "Inativo"}
                  </StatusBadge>
                </td>
                <td className="py-4 pr-4 text-right">
                  <div className="inline-flex items-center gap-3">
                    <span className="text-xs text-muted-foreground">
                      {user.active ? "Liberado" : "Bloqueado"}
                    </span>
                    <Switch
                      checked={user.active}
                      onCheckedChange={(active) => setActive(user, active)}
                    />
                  </div>
                </td>
              </tr>
            );
          })}
        </tbody>
      </table>
    </div>
  );

  const cards = (
    <div className="grid gap-3">
      {users.map((user) => {
        const currentRole = user.roles.includes("admin")
          ? "admin"
          : user.roles.includes("supervisor")
            ? "supervisor"
            : user.roles.includes("seller")
              ? "seller"
              : (user.roles[0] ?? "user");
        return (
          <GlassCard key={user.id} className="p-4">
            <div className="flex items-start justify-between gap-3">
              <div>
                <p className="font-medium text-foreground">{user.name || "Sem nome"}</p>
                <p className="mt-1 text-xs text-muted-foreground">{user.email || "Sem email"}</p>
              </div>
              <StatusBadge tone={user.active ? "success" : "neutral"}>
                {user.active ? "Ativo" : "Inativo"}
              </StatusBadge>
            </div>
            <div className="mt-4 grid gap-3 sm:grid-cols-2">
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">
                  Papel
                </p>
                <div className="mt-2">
                  {["seller", "supervisor"].includes(currentRole) ||
                  (currentRole === "admin" && isSuperAdmin) ? (
                    <Select
                      value={currentRole}
                      onValueChange={(value) => setRole(user, value as ManagedRole)}
                    >
                      <SelectTrigger>
                        <SelectValue />
                      </SelectTrigger>
                      <SelectContent>
                        {isSuperAdmin ? <SelectItem value="admin">Super Admin</SelectItem> : null}
                        <SelectItem value="seller">Vendedor</SelectItem>
                        <SelectItem value="supervisor">Supervisor</SelectItem>
                      </SelectContent>
                    </Select>
                  ) : (
                    <Badge variant="secondary">{roleLabel[currentRole] ?? currentRole}</Badge>
                  )}
                </div>
              </div>
              <div className="rounded-2xl border border-border bg-foreground/[0.03] p-3">
                <p className="text-[11px] uppercase tracking-[0.2em] text-muted-foreground">
                  Acesso
                </p>
                <div className="mt-2 flex items-center justify-between gap-3">
                  <span className="text-sm text-foreground">
                    {user.active ? "Liberado" : "Bloqueado"}
                  </span>
                  <Switch
                    checked={user.active}
                    onCheckedChange={(active) => setActive(user, active)}
                  />
                </div>
              </div>
            </div>
          </GlassCard>
        );
      })}
    </div>
  );

  if (runtime.isLoading) {
    return (
      <div className="flex justify-center py-12">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
      </div>
    );
  }
  if (!canManageUsers) {
    return (
      <div className="pb-8" data-testid="admin-users-denied">
        <EmptyState
          icon={Lock}
          title="Acesso restrito a quem administra usuários"
          description="Sua conta não tem permissão para criar acessos ou mudar papéis. Fale com a Diretoria da sua empresa."
        />
      </div>
    );
  }

  return (
    <div className="space-y-6 pb-8">
      <PageHeader
        eyebrow="Administração"
        title="Gestão de usuários"
        description="Crie acessos, defina papéis e controle quem permanece ativo na operação."
        meta={[
          { label: "Ativos", value: String(currentCount), tone: "success" },
          { label: "Total", value: String(users.length), tone: "info" },
        ]}
        actions={
          <div className="flex flex-wrap gap-2">
            {canPickEmpresa && availableEmpresas.length > 1 ? (
              <Select value={empresaId ?? undefined} onValueChange={setPickedEmpresaId}>
                <SelectTrigger className="min-w-48" aria-label="Empresa">
                  <SelectValue placeholder="Empresa" />
                </SelectTrigger>
                <SelectContent>
                  {availableEmpresas.map((empresa) => (
                    <SelectItem key={empresa.id} value={empresa.id}>
                      {empresa.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            ) : null}
            <Button
              variant="outline"
              size="icon"
              onClick={loadUsers}
              disabled={loading}
              aria-label="Atualizar usuários"
            >
              <RefreshCw className={`h-4 w-4 ${loading ? "animate-spin" : ""}`} />
            </Button>
            <Button onClick={() => setOpen(true)}>
              <Plus className="mr-2 h-4 w-4" />
              Adicionar usuário
            </Button>
          </div>
        }
      />

      {loading && users.length === 0 ? (
        <div className="flex justify-center py-12">
          <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        </div>
      ) : users.length === 0 ? (
        <EmptyState
          icon={Users}
          title="Nenhum usuário encontrado"
          description="Crie o primeiro acesso para liberar a equipe."
          action={
            <Button onClick={() => setOpen(true)}>
              <Plus className="mr-2 h-4 w-4" />
              Adicionar usuário
            </Button>
          }
        />
      ) : (
        <ResponsiveDataView
          title="Usuários cadastrados"
          description="No desktop, a tabela mantém o controle operacional; no mobile, os cartões deixam a gestão mais rápida."
          table={<GlassCard className="p-4">{table}</GlassCard>}
          cards={cards}
        />
      )}

      {employmentLinkOn && empresaId ? (
        <UserEmploymentLinkPanel
          empresaId={empresaId}
          roleLabel={(role) => roleLabel[role] ?? role}
        />
      ) : null}

      <Dialog open={open} onOpenChange={setOpen}>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Adicionar usuário</DialogTitle>
            <DialogDescription>
              O email será confirmado automaticamente. Envie a senha temporária ao novo usuário por
              um canal seguro.
            </DialogDescription>
          </DialogHeader>
          <form onSubmit={createUser} className="space-y-4">
            <div className="space-y-2">
              <Label htmlFor="admin-user-name">Nome</Label>
              <Input
                id="admin-user-name"
                value={form.name}
                onChange={(event) => setForm({ ...form, name: event.target.value })}
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="admin-user-email">Email</Label>
              <Input
                id="admin-user-email"
                type="email"
                value={form.email}
                onChange={(event) => setForm({ ...form, email: event.target.value })}
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="admin-user-cpf">CPF</Label>
              <Input
                id="admin-user-cpf"
                inputMode="numeric"
                value={form.cpf}
                onChange={(event) => setForm({ ...form, cpf: event.target.value })}
                placeholder="Somente números"
                required
              />
            </div>
            <div className="space-y-2">
              <Label htmlFor="admin-user-password">Senha temporária</Label>
              <Input
                id="admin-user-password"
                type="password"
                minLength={12}
                value={form.password}
                onChange={(event) => setForm({ ...form, password: event.target.value })}
                required
              />
            </div>
            <div className="space-y-2">
              <Label>Papel</Label>
              <Select
                value={form.role}
                onValueChange={(role) => setForm({ ...form, role: role as ManagedRole })}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="seller">Vendedor</SelectItem>
                  <SelectItem value="supervisor">Supervisor</SelectItem>
                  <SelectItem value="franchise_manager">Gestor de franquia</SelectItem>
                  <SelectItem value="sales_manager">Gestor de vendas</SelectItem>
                  {isSuperAdmin ? (
                    <SelectItem value="c_level">Diretoria (EVA Flow)</SelectItem>
                  ) : null}
                </SelectContent>
              </Select>
            </div>
            <DialogFooter>
              <Button type="button" variant="outline" onClick={() => setOpen(false)}>
                Cancelar
              </Button>
              <Button type="submit" disabled={saving}>
                {saving ? "Criando..." : "Criar usuário"}
              </Button>
            </DialogFooter>
          </form>
        </DialogContent>
      </Dialog>
    </div>
  );
}
