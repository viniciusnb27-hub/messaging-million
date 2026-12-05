import { useCallback, useEffect, useState } from "react";
import { History, RefreshCw } from "lucide-react";
import { toast } from "sonner";
import { rawRpc } from "@/integrations/supabase/rpc";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Switch } from "@/components/ui/switch";
import { GlassCard } from "@/components/eva";
import {
  EMPLOYMENT_TYPES,
  ONLY_C_LEVEL_TEXT,
  RPC_USER_EMPLOYMENT_SET,
  RPC_USER_FIELD_MODE_SET,
  RPC_USER_WORK_HISTORY,
  RPC_USER_WORK_LIST,
  commissionDivergence,
  describeHistoryEntry,
  draftFromEmployment,
  employmentRpcArgs,
  formatCnpj,
  formatDateBr,
  formatDateTimeBr,
  moduleSeals,
  parseWorkHistory,
  parseWorkList,
  typeUsesCnpj,
  validateEmploymentDraft,
  workErrorMessage,
  type EmploymentDraft,
  type EmploymentType,
  type WorkHistoryEntry,
  type WorkList,
  type WorkUser,
} from "@/lib/eva/users-employment-link";

type Props = { empresaId: string; roleLabel: (role: string) => string };

/** Vínculo trabalhista e PAP por usuário (flag eva.users_employment_link). Só o C-Level altera. */
export function UserEmploymentLinkPanel({ empresaId, roleLabel }: Props) {
  const [data, setData] = useState<WorkList | null>(null);
  const [loading, setLoading] = useState(true);

  const load = useCallback(async () => {
    setLoading(true);
    const { data: raw, error } = await rawRpc(RPC_USER_WORK_LIST, { p_empresa_id: empresaId });
    if (error) toast.error(workErrorMessage(error, "Não foi possível carregar os vínculos."));
    else setData(parseWorkList(raw));
    setLoading(false);
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  return (
    <section className="space-y-3" data-testid="user-employment-panel">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="text-base font-semibold text-foreground">Vínculo e PAP</h2>
          <p className="text-sm text-muted-foreground">
            Os módulos convivem: o mesmo usuário pode ter papel, ser vendedor interno e fazer PAP.
          </p>
        </div>
        <Button
          variant="outline"
          size="icon"
          onClick={() => void load()}
          disabled={loading}
          aria-label="Atualizar vínculos"
        >
          <RefreshCw className={`h-4 w-4 ${loading ? "animate-spin" : ""}`} />
        </Button>
      </div>
      {data && data.users.length === 0 ? (
        <p className="text-sm text-muted-foreground">Nenhum usuário nesta empresa.</p>
      ) : null}
      <div className="grid gap-3 lg:grid-cols-2">
        {data?.users.map((user) => (
          <UserCard
            key={user.userId}
            empresaId={empresaId}
            user={user}
            canEdit={data.canEdit}
            roleLabel={roleLabel}
            onChanged={load}
          />
        ))}
      </div>
    </section>
  );
}

function UserCard({
  empresaId,
  user,
  canEdit,
  roleLabel,
  onChanged,
}: {
  empresaId: string;
  user: WorkUser;
  canEdit: boolean;
  roleLabel: (role: string) => string;
  onChanged: () => Promise<void>;
}) {
  const [draft, setDraft] = useState<EmploymentDraft>(() => draftFromEmployment(user.employment));
  const [busy, setBusy] = useState(false);
  const [history, setHistory] = useState<WorkHistoryEntry[] | null>(null);

  useEffect(() => {
    setDraft(draftFromEmployment(user.employment));
  }, [user.employment]);

  const divergence = commissionDivergence(user);
  const papDisabled = !canEdit || busy;
  const usesCnpj = draft.type !== "" && typeUsesCnpj(draft.type);
  const nid = `emp-${user.userId}`;

  const togglePap = async (enabled: boolean) => {
    setBusy(true);
    const { error } = await rawRpc(RPC_USER_FIELD_MODE_SET, {
      p_empresa_id: empresaId,
      p_user_id: user.userId,
      p_enabled: enabled,
    });
    if (error) toast.error(workErrorMessage(error, "Não foi possível alterar o PAP."));
    else {
      toast.success(enabled ? "PAP ligado" : "PAP desligado");
      await onChanged();
    }
    setBusy(false);
  };

  const saveEmployment = async () => {
    const problem = validateEmploymentDraft(draft);
    if (problem) {
      toast.error(problem);
      return;
    }
    setBusy(true);
    const { error } = await rawRpc(
      RPC_USER_EMPLOYMENT_SET,
      employmentRpcArgs(empresaId, user.userId, draft),
    );
    if (error) toast.error(workErrorMessage(error, "Não foi possível salvar o vínculo."));
    else {
      toast.success("Vínculo salvo");
      await onChanged();
    }
    setBusy(false);
  };

  const toggleHistory = async () => {
    if (history) {
      setHistory(null);
      return;
    }
    const { data: raw, error } = await rawRpc(RPC_USER_WORK_HISTORY, {
      p_empresa_id: empresaId,
      p_user_id: user.userId,
    });
    if (error) toast.error(workErrorMessage(error, "Não foi possível carregar o histórico."));
    else setHistory(parseWorkHistory(raw));
  };

  return (
    <GlassCard className="min-w-0 space-y-4 p-4" data-testid={`user-work-${user.userId}`}>
      <div className="min-w-0">
        <p className="truncate font-medium text-foreground">{user.name || "Sem nome"}</p>
        <p className="truncate text-xs text-muted-foreground">{user.email || "Sem email"}</p>
        <div className="mt-2 flex flex-wrap gap-1.5">
          {moduleSeals(user, roleLabel).map((seal) => (
            <Badge key={seal.key} variant="secondary">
              {seal.label}
            </Badge>
          ))}
        </div>
      </div>

      <div className="space-y-1">
        <div className="flex items-center justify-between gap-3">
          <Label htmlFor={`${nid}-pap`}>Faz PAP (vendedor externo)</Label>
          <Switch
            id={`${nid}-pap`}
            checked={user.fieldEnabled}
            disabled={papDisabled}
            onCheckedChange={(value) => void togglePap(value)}
          />
        </div>
        {!user.hasSellerProfile ? (
          <p className="text-xs text-muted-foreground">
            Sem perfil de vendedor: ao ligar o PAP o perfil é criado com o vínculo marcado abaixo.
          </p>
        ) : user.businessUnitMissing ? (
          <p className="text-xs text-muted-foreground">comissão pendente: definir unidade</p>
        ) : null}
      </div>

      <div className="space-y-3">
        <div className="grid gap-3 sm:grid-cols-2">
          <div className="space-y-1">
            <Label htmlFor={`${nid}-type`}>Vínculo</Label>
            <select
              id={`${nid}-type`}
              className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm text-foreground disabled:opacity-60"
              value={draft.type}
              disabled={!canEdit || busy}
              onChange={(event) =>
                setDraft({ ...draft, type: event.target.value as EmploymentType | "" })
              }
            >
              <option value="">Escolha</option>
              {EMPLOYMENT_TYPES.map((type) => (
                <option key={type} value={type}>
                  {type}
                </option>
              ))}
            </select>
          </div>
          <div className="space-y-1">
            <Label htmlFor={`${nid}-start`}>Início</Label>
            <Input
              id={`${nid}-start`}
              type="date"
              value={draft.startedAt}
              disabled={!canEdit || busy}
              onChange={(event) => setDraft({ ...draft, startedAt: event.target.value })}
            />
          </div>
        </div>
        {usesCnpj ? (
          <div className="space-y-1">
            <Label htmlFor={`${nid}-cnpj`}>CNPJ (opcional)</Label>
            <Input
              id={`${nid}-cnpj`}
              inputMode="numeric"
              placeholder="00.000.000/0000-00"
              value={draft.cnpj}
              disabled={!canEdit || busy}
              onChange={(event) => setDraft({ ...draft, cnpj: formatCnpj(event.target.value) })}
            />
          </div>
        ) : null}
        {divergence ? (
          <p className="text-xs text-muted-foreground" data-testid="commission-divergence">
            Comissão usa {divergence}
          </p>
        ) : null}
        {user.employment?.updatedAt ? (
          <p className="text-xs text-muted-foreground">
            Alterado por {user.employment.updatedByName || "usuário"} em{" "}
            {formatDateTimeBr(user.employment.updatedAt)}
            {user.employment.startedAt
              ? ` · início ${formatDateBr(user.employment.startedAt)}`
              : ""}
          </p>
        ) : null}
        <div className="flex flex-wrap items-center gap-2">
          <Button size="sm" disabled={!canEdit || busy} onClick={() => void saveEmployment()}>
            Salvar vínculo
          </Button>
          <Button size="sm" variant="outline" onClick={() => void toggleHistory()}>
            <History className="mr-2 h-4 w-4" />
            {history ? "Ocultar histórico" : "Ver histórico"}
          </Button>
          {!canEdit ? (
            <span className="text-xs text-muted-foreground">{ONLY_C_LEVEL_TEXT}</span>
          ) : null}
        </div>
      </div>

      {history ? (
        history.length === 0 ? (
          <p className="text-xs text-muted-foreground">Nenhuma alteração registrada.</p>
        ) : (
          <ul className="space-y-1.5" data-testid="work-history">
            {history.map((entry) => (
              <li key={entry.id} className="text-xs text-muted-foreground">
                <span className="text-foreground">{describeHistoryEntry(entry)}</span>
                {" · "}
                {entry.actorName || "usuário"} · {formatDateTimeBr(entry.createdAt)}
                {entry.reason ? ` · ${entry.reason}` : ""}
              </li>
            ))}
          </ul>
        )
      ) : null}
    </GlassCard>
  );
}
