import { useEffect, useState } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { PageHeader, GlassCard } from "@/components/eva";
import { SpaceDestinations } from "@/components/eva/HubCardGrid";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { useSelectedEmpresaName } from "@/hooks/useSelectedEmpresaName";
import { getSelectedEmpresaId } from "@/lib/empresa-selection";
import type { CLevelDestination } from "@/lib/eva/c-level-spaces";
import {
  NFSE_REGIME_LABEL,
  normalizeNfseOverview,
  settingsToPayload,
  type NfseSettings,
} from "@/lib/eva/nfse";
import { callEvaV11Command, useEvaV11ReadModel } from "@/lib/eva/v11/api";
import { useAuthStore } from "@/stores/authStore";

// Os dados fiscais já moram nas telas do dinheiro; esta página reúne o acesso a eles
// sem duplicar a edição (cada dado é editado em um lugar só).
const FISCAL_SHORTCUTS: readonly CLevelDestination[] = [
  {
    label: "Empresa emissora e notas fiscais",
    href: "/financeiro/notas-fiscais",
    description: "Quem emite a nota de serviço a cada pagamento, com status e reemissão",
  },
  {
    label: "Imposto e comissão das revendas",
    href: "/gestao/equipe?aba=revendas",
    description: "Alíquota de referência e regras de repasse de cada revenda",
  },
];

function formatCnpj(value: string): string {
  const d = value.replace(/\D/g, "");
  if (d.length !== 14) return value;
  return `${d.slice(0, 2)}.${d.slice(2, 5)}.${d.slice(5, 8)}/${d.slice(8, 12)}-${d.slice(12)}`;
}

function Field({ label, value }: { label: string; value: string }) {
  return (
    <div className="space-y-1">
      <dt className="text-xs text-muted-foreground">{label}</dt>
      <dd className="text-sm font-medium">{value || "Não informado"}</dd>
    </div>
  );
}

/**
 * Empresa emissora da nota fiscal. Os dados vêm da configuração fiscal que já existe
 * (a mesma da tela de Notas fiscais) e são gravados pela mesma RPC, preservando o resto.
 * Razão social e endereço ainda não têm cadastro próprio.
 */
function IssuerCard() {
  const userId = useAuthStore((state) => state.user?.id);
  const empresaId = getSelectedEmpresaId(userId);
  const queryClient = useQueryClient();
  const overview = useEvaV11ReadModel<unknown>({
    name: "eva_nfse_overview",
    args: { p_empresa_id: empresaId, p_status: null, p_limit: 1 },
    enabled: Boolean(empresaId),
  });
  const data = normalizeNfseOverview(overview.data);
  const [form, setForm] = useState<NfseSettings>(data.settings);
  const [editing, setEditing] = useState(false);
  useEffect(() => {
    if (overview.data && !editing) setForm(normalizeNfseOverview(overview.data).settings);
  }, [overview.data, editing]);

  const save = useMutation({
    mutationFn: () =>
      callEvaV11Command("eva_nfse_settings_save", {
        p_empresa_id: empresaId,
        p_settings: settingsToPayload(form),
      }),
    onSuccess: () => {
      toast.success("Dados da empresa emissora salvos.");
      setEditing(false);
      void queryClient.invalidateQueries({ queryKey: ["eva-v11", "eva_nfse_overview"] });
    },
    onError: () => toast.error("Não foi possível salvar. Confira os dados e tente de novo."),
  });

  if (overview.isLoading) {
    return <GlassCard className="p-5 text-sm text-muted-foreground">Carregando…</GlassCard>;
  }
  if (overview.isError) {
    return (
      <GlassCard className="p-5 text-sm text-muted-foreground">
        Você não tem acesso aos dados fiscais desta empresa.
      </GlassCard>
    );
  }

  const s = data.settings;
  const cnpjOk = form.cnpjPrestador.replace(/\D/g, "").length === 14;
  return (
    <GlassCard className="space-y-4 p-5">
      <div>
        <h2 className="font-semibold">Empresa emissora da nota fiscal</h2>
        <p className="mt-1 text-xs text-muted-foreground">
          É o CNPJ que emite a nota de serviço a cada pagamento.
        </p>
      </div>
      {editing ? (
        <div className="grid gap-4 sm:grid-cols-2">
          <div className="space-y-1.5">
            <Label htmlFor="empresa-cnpj">CNPJ</Label>
            <Input
              id="empresa-cnpj"
              inputMode="numeric"
              value={form.cnpjPrestador}
              onChange={(e) => setForm({ ...form, cnpjPrestador: e.target.value })}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="empresa-im">Inscrição municipal</Label>
            <Input
              id="empresa-im"
              value={form.inscricaoMunicipal}
              onChange={(e) => setForm({ ...form, inscricaoMunicipal: e.target.value })}
            />
          </div>
          <div className="space-y-1.5">
            <Label htmlFor="empresa-regime">Regime tributário</Label>
            <select
              id="empresa-regime"
              className="h-10 w-full rounded-md border border-input bg-background px-3 text-sm"
              value={form.regimeTributario}
              onChange={(e) => setForm({ ...form, regimeTributario: e.target.value })}
            >
              <option value="">Selecione</option>
              {Object.entries(NFSE_REGIME_LABEL).map(([key, label]) => (
                <option key={key} value={key}>
                  {label}
                </option>
              ))}
            </select>
          </div>
          <div className="flex flex-col gap-2 sm:col-span-2 sm:flex-row">
            <Button
              className="w-full sm:w-auto"
              disabled={save.isPending || !cnpjOk}
              onClick={() => save.mutate()}
            >
              Salvar
            </Button>
            <Button
              variant="outline"
              className="w-full sm:w-auto"
              onClick={() => {
                setForm(s);
                setEditing(false);
              }}
            >
              Cancelar
            </Button>
          </div>
        </div>
      ) : (
        <>
          <dl className="grid gap-4 sm:grid-cols-2">
            <Field label="CNPJ" value={s.cnpjPrestador ? formatCnpj(s.cnpjPrestador) : ""} />
            <Field label="Inscrição municipal" value={s.inscricaoMunicipal} />
            <Field label="Regime tributário" value={NFSE_REGIME_LABEL[s.regimeTributario] ?? ""} />
            <Field label="Município (código IBGE)" value={s.municipioPrestacaoIbge} />
          </dl>
          {data.canManage ? (
            <Button variant="outline" className="w-full sm:w-auto" onClick={() => setEditing(true)}>
              Editar
            </Button>
          ) : null}
        </>
      )}
    </GlassCard>
  );
}

export default function CompanyDataV11Page() {
  const empresaName = useSelectedEmpresaName();
  return (
    <div className="space-y-6 pb-10">
      <PageHeader
        eyebrow="Empresa"
        title="Dados da empresa"
        description="A empresa em que você está trabalhando e onde ficam seus dados fiscais."
      />
      <GlassCard className="p-5">
        <p className="text-xs font-semibold uppercase tracking-[0.2em] text-primary/80">Empresa</p>
        <p className="mt-2 text-lg font-semibold">{empresaName ?? "—"}</p>
      </GlassCard>
      <IssuerCard />
      <SpaceDestinations title="Dados fiscais" destinations={FISCAL_SHORTCUTS} />
    </div>
  );
}
