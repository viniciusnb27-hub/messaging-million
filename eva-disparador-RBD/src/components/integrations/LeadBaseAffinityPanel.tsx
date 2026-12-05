import { useEffect, useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Plus, Trash2 } from "lucide-react";
import { GlassCard, StatusBadge } from "@/components/eva";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Skeleton } from "@/components/ui/skeleton";
import {
  describeBaseError,
  fetchBasePanel,
  fetchBaseConfig,
  fetchBaseRegions,
  saveBaseConfig,
} from "@/lib/eva/campaigns/lead-base-client";
import {
  CHANNEL_LABEL,
  EMPTY_AFFINITY_FORM,
  FIXED_RULE_GROUPS,
  TARGET_LIMIT,
  formToRules,
  parseTargetInput,
  rulesToForm,
  type AffinityForm,
  type AffinityTarget,
} from "@/lib/eva/lead-vault/affinity-rules";
import { AFFINITY_PRODUCT_LABEL } from "@/lib/eva/lead-vault/affinity-products";
import type { LeadBaseRegionBy } from "@/lib/eva/lead-vault/server-runtime";

const REGION_BUTTONS: Array<[LeadBaseRegionBy, string]> = [
  ["ddd", "Por DDD"],
  ["cidade", "Por cidade"],
  ["segmento", "Por segmento"],
  ["praca", "Por praça"],
];
const REGION_TITLE: Record<LeadBaseRegionBy, string> = {
  ddd: "DDD",
  cidade: "cidade",
  segmento: "segmento",
  praca: "praça do piloto",
};

/**
 * Afinidade por produto no cartão "Base de Leads": a nota de 0 a 100 de cada contato para o produto,
 * os pesos que a Diretoria edita, os DDDs e cidades alvo da fila diária (para casar com os anúncios
 * da mesma região) e o painel produto por DDD ou cidade. Só a Diretoria vê. Nenhum telefone aqui.
 */

const n = (value: number) => value.toLocaleString("pt-BR");

const PRACA_LABEL: Record<string, string> = {
  curitiba: "Curitiba e região",
  porto_alegre: "Porto Alegre e região",
};
function regionLabel(by: LeadBaseRegionBy, key: string): string {
  if (by === "praca") return PRACA_LABEL[key] ?? (key === "-" ? "Fora do piloto" : key);
  if (by === "segmento") return key === "-" ? "Sem segmento" : key.replace(/_/g, " ");
  return key;
}

export function LeadBaseAffinityPanel({ empresaId }: { empresaId: string }) {
  const client = useQueryClient();
  // Mesma consulta do painel principal (o React Query junta as duas): só aparece com a Base ligada.
  const panel = useQuery({
    queryKey: ["eva", "lead-base-panel", empresaId],
    queryFn: () => fetchBasePanel(empresaId),
    retry: false,
  });
  const [product, setProduct] = useState("mobimedical");
  const [by, setBy] = useState<LeadBaseRegionBy>("ddd");
  const config = useQuery({
    queryKey: ["eva", "lead-base-config", empresaId, product],
    queryFn: () => fetchBaseConfig(empresaId, product),
    retry: false,
    enabled: panel.data?.enabled === true,
  });
  const regions = useQuery({
    queryKey: ["eva", "lead-base-regions", empresaId, product, by],
    queryFn: () => fetchBaseRegions(empresaId, product, by),
    retry: false,
    enabled: panel.data?.enabled === true,
  });

  const [form, setForm] = useState<AffinityForm>(EMPTY_AFFINITY_FORM);
  const [targets, setTargets] = useState<AffinityTarget[]>([]);
  const [problems, setProblems] = useState<string[]>([]);
  useEffect(() => {
    if (!config.data) return;
    setForm(rulesToForm(config.data.rules));
    setTargets(config.data.targets.map((t) => ({ type: t.type, uf: t.uf, key: t.key })));
    setProblems([]);
  }, [config.data]);

  const save = useMutation({
    mutationFn: async () => {
      const { rules, errors } = formToRules(form);
      if (errors.length > 0) {
        setProblems(errors);
        throw new Error("invalid");
      }
      setProblems([]);
      return saveBaseConfig({ empresaId, product, rules, targets });
    },
    onSuccess: () => {
      void client.invalidateQueries({ queryKey: ["eva", "lead-base-config", empresaId, product] });
      void client.invalidateQueries({ queryKey: ["eva", "lead-base-regions", empresaId, product] });
    },
  });

  const current = config.data?.products.find((p) => p.key === product);
  const [kind, setKind] = useState<"ddd" | "cidade">("ddd");
  const [targetValue, setTargetValue] = useState("");
  const [targetUf, setTargetUf] = useState("");
  const [targetError, setTargetError] = useState<string | null>(null);
  const addTarget = () => {
    const parsed = parseTargetInput(kind, targetValue, targetUf);
    if (typeof parsed === "string") return setTargetError(parsed);
    if (targets.length >= TARGET_LIMIT) return setTargetError(`No máximo ${TARGET_LIMIT} alvos.`);
    if (
      targets.some(
        (t) =>
          t.type === parsed.type &&
          t.uf === parsed.uf &&
          t.key.toUpperCase() === parsed.key.toUpperCase(),
      )
    )
      return setTargetError("Esse alvo já está na lista.");
    setTargets([...targets, parsed]);
    setTargetValue("");
    setTargetUf("");
    setTargetError(null);
  };

  const setFixed = (id: string, value: string) =>
    setForm((f) => ({ ...f, fixed: { ...f.fixed, [id]: value } }));
  const setRow = (
    list: "cnae" | "region" | "cnaeB2b" | "regionB2b",
    index: number,
    patch: { key?: string; weight?: string },
  ) =>
    setForm((f) => ({
      ...f,
      [list]: f[list].map((row, i) => (i === index ? { ...row, ...patch } : row)),
    }));

  if (panel.data?.enabled !== true) return null;
  return (
    <GlassCard className="space-y-5 p-5" as="section">
      <div className="flex flex-wrap items-start justify-between gap-3">
        <div className="min-w-0">
          <h3 className="text-base font-semibold" data-testid="lead-base-affinity">
            Afinidade por produto
          </h3>
          <p className="mt-1 text-sm text-muted-foreground">
            Cada contato recebe uma nota de 0 a 100 para o produto. A fila diária vai da maior nota
            para a menor, dentro de P1 e depois P2, nos DDDs e cidades que você escolher.
          </p>
        </div>
        {current ? (
          <StatusBadge tone={current.active ? "success" : "neutral"}>
            {CHANNEL_LABEL[current.channel] ?? current.channel}
          </StatusBadge>
        ) : null}
      </div>

      <div className="grid gap-3 sm:grid-cols-2">
        <div className="space-y-2">
          <Label>Produto</Label>
          <Select value={product} onValueChange={setProduct}>
            <SelectTrigger aria-label="Produto da afinidade">
              <SelectValue />
            </SelectTrigger>
            <SelectContent>
              {(
                config.data?.products ?? [{ key: "mobimedical", name: "MobiMedical", active: true }]
              ).map((p) => (
                <SelectItem key={p.key} value={p.key}>
                  {AFFINITY_PRODUCT_LABEL[p.key] ?? p.name}
                  {p.active ? "" : " (em preparação)"}
                </SelectItem>
              ))}
            </SelectContent>
          </Select>
        </div>
      </div>

      {config.isLoading ? (
        <div className="space-y-2" aria-busy="true">
          <Skeleton className="h-16 w-full" />
        </div>
      ) : config.isError ? (
        <div className="space-y-3">
          <p role="alert" className="text-sm text-destructive">
            {describeBaseError(config.error)}
          </p>
          <Button variant="outline" className="min-h-11" onClick={() => void config.refetch()}>
            Tentar novamente
          </Button>
        </div>
      ) : (
        <>
          {current && !current.active ? (
            <p className="text-sm text-muted-foreground">
              Este produto está em preparação: dá para deixar os pesos prontos, mas a nota só é
              calculada e a fila só o atende quando ele for ligado pela equipe técnica.
            </p>
          ) : null}

          <div className="space-y-4">
            <h4 className="text-sm font-semibold">Pesos da nota</h4>
            <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
              <div className="space-y-2">
                <Label htmlFor="afin-base">Celular válido</Label>
                <Input
                  id="afin-base"
                  inputMode="numeric"
                  value={form.base}
                  onChange={(e) => setForm((f) => ({ ...f, base: e.target.value }))}
                />
              </div>
            </div>
            {FIXED_RULE_GROUPS.map((group) => (
              <div key={group.type} className="space-y-2">
                <p className="text-sm font-medium">{group.title}</p>
                <div className="grid gap-3 sm:grid-cols-2 xl:grid-cols-4">
                  {group.items.map(([key, label]) => {
                    const id = `${group.type}:${key}`;
                    return (
                      <div key={id} className="space-y-2">
                        <Label
                          htmlFor={`afin-${group.type}-${key}`}
                          className="text-xs text-muted-foreground"
                        >
                          {label}
                        </Label>
                        <Input
                          id={`afin-${group.type}-${key}`}
                          inputMode="numeric"
                          placeholder="0"
                          value={form.fixed[id] ?? ""}
                          onChange={(e) => setFixed(id, e.target.value)}
                        />
                      </div>
                    );
                  })}
                </div>
              </div>
            ))}

            <PairList
              title="Atividade (CNAE, pelo começo do número)"
              keyLabel="CNAE"
              keyPlaceholder="8630"
              rows={form.cnae}
              onChange={(index, patch) => setRow("cnae", index, patch)}
              onAdd={() => setForm((f) => ({ ...f, cnae: [...f.cnae, { key: "", weight: "" }] }))}
              onRemove={(index) =>
                setForm((f) => ({ ...f, cnae: f.cnae.filter((_, i) => i !== index) }))
              }
            />
            <PairList
              title="Atividade B2B (CNAE, pelo começo do número)"
              keyLabel="CNAE"
              keyPlaceholder="5611"
              rows={form.cnaeB2b}
              onChange={(index, patch) => setRow("cnaeB2b", index, patch)}
              onAdd={() =>
                setForm((f) => ({ ...f, cnaeB2b: [...f.cnaeB2b, { key: "", weight: "" }] }))
              }
              onRemove={(index) =>
                setForm((f) => ({ ...f, cnaeB2b: f.cnaeB2b.filter((_, i) => i !== index) }))
              }
            />
            <PairList
              title="Região (UF ou DDD)"
              keyLabel="UF ou DDD"
              keyPlaceholder="PR ou 41"
              rows={form.region}
              onChange={(index, patch) => setRow("region", index, patch)}
              onAdd={() =>
                setForm((f) => ({ ...f, region: [...f.region, { key: "", weight: "" }] }))
              }
              onRemove={(index) =>
                setForm((f) => ({ ...f, region: f.region.filter((_, i) => i !== index) }))
              }
            />
            <PairList
              title="Região B2B (UF ou DDD)"
              keyLabel="UF ou DDD"
              keyPlaceholder="PR ou 41"
              rows={form.regionB2b}
              onChange={(index, patch) => setRow("regionB2b", index, patch)}
              onAdd={() =>
                setForm((f) => ({ ...f, regionB2b: [...f.regionB2b, { key: "", weight: "" }] }))
              }
              onRemove={(index) =>
                setForm((f) => ({ ...f, regionB2b: f.regionB2b.filter((_, i) => i !== index) }))
              }
            />
          </div>

          <div className="space-y-3">
            <h4 className="text-sm font-semibold">Alvos da fila diária</h4>
            <p className="text-sm text-muted-foreground">
              {targets.length === 0
                ? "Sem alvo, a fila usa todas as regiões. Escolha DDDs ou cidades para casar com os anúncios da mesma região."
                : "A fila só pega contatos destes DDDs e cidades."}
            </p>
            {targets.length > 0 ? (
              <ul className="flex flex-wrap gap-2">
                {targets.map((t, index) => (
                  <li
                    key={`${t.type}:${t.uf}:${t.key}`}
                    className="flex items-center gap-2 rounded-full border border-border/70 py-1 pl-3 pr-1 text-sm"
                  >
                    {t.type === "ddd" ? `DDD ${t.key}` : `${t.key}/${t.uf}`}
                    <Button
                      variant="ghost"
                      size="icon"
                      className="size-8"
                      aria-label={`Tirar ${t.type === "ddd" ? `o DDD ${t.key}` : `a cidade ${t.key}`}`}
                      onClick={() => setTargets(targets.filter((_, i) => i !== index))}
                    >
                      <Trash2 aria-hidden="true" />
                    </Button>
                  </li>
                ))}
              </ul>
            ) : null}
            <div className="grid gap-3 sm:grid-cols-4">
              <div className="space-y-2">
                <Label>Tipo de alvo</Label>
                <Select value={kind} onValueChange={(v) => setKind(v as "ddd" | "cidade")}>
                  <SelectTrigger aria-label="Tipo de alvo">
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="ddd">DDD</SelectItem>
                    <SelectItem value="cidade">Cidade</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label htmlFor="afin-alvo">{kind === "ddd" ? "DDD" : "Cidade"}</Label>
                <Input
                  id="afin-alvo"
                  value={targetValue}
                  placeholder={kind === "ddd" ? "41" : "Curitiba"}
                  onChange={(e) => setTargetValue(e.target.value)}
                />
              </div>
              {kind === "cidade" ? (
                <div className="space-y-2">
                  <Label htmlFor="afin-alvo-uf">UF</Label>
                  <Input
                    id="afin-alvo-uf"
                    maxLength={2}
                    value={targetUf}
                    placeholder="PR"
                    onChange={(e) => setTargetUf(e.target.value)}
                  />
                </div>
              ) : null}
              <div className="flex items-end">
                <Button variant="outline" className="min-h-11" onClick={addTarget}>
                  <Plus aria-hidden="true" />
                  Adicionar alvo
                </Button>
              </div>
            </div>
            {targetError ? (
              <p role="alert" className="text-sm text-destructive">
                {targetError}
              </p>
            ) : null}
          </div>

          {problems.length > 0 ? (
            <ul role="alert" className="space-y-1 text-sm text-destructive">
              {problems.map((p) => (
                <li key={p}>{p}</li>
              ))}
            </ul>
          ) : null}
          <div className="flex flex-wrap items-center gap-3">
            <Button className="min-h-11" disabled={save.isPending} onClick={() => save.mutate()}>
              {save.isPending ? "Salvando…" : "Salvar pesos e alvos"}
            </Button>
            {save.isSuccess ? (
              <span role="status" className="text-sm text-success">
                Salvo. As notas são refeitas aos poucos, à noite.
              </span>
            ) : null}
            {save.isError && problems.length === 0 ? (
              <span role="alert" className="text-sm text-destructive">
                {describeBaseError(save.error)}
              </span>
            ) : null}
          </div>
        </>
      )}

      <div className="space-y-3 border-t border-border/55 pt-5">
        <div className="flex flex-wrap items-center justify-between gap-3">
          <h4 className="text-sm font-semibold">
            {AFFINITY_PRODUCT_LABEL[product] ?? product} por {REGION_TITLE[by]}
          </h4>
          <div className="flex flex-wrap gap-2" role="group" aria-label="Ver por">
            {REGION_BUTTONS.map(([key, label]) => (
              <Button
                key={key}
                size="sm"
                variant={by === key ? "default" : "outline"}
                className="min-h-11"
                aria-pressed={by === key}
                onClick={() => setBy(key)}
              >
                {label}
              </Button>
            ))}
          </div>
        </div>
        {regions.isLoading ? (
          <Skeleton className="h-16 w-full" />
        ) : regions.isError ? (
          <p role="alert" className="text-sm text-destructive">
            {describeBaseError(regions.error)}
          </p>
        ) : (regions.data?.rows ?? []).length === 0 ? (
          <p className="text-sm text-muted-foreground">
            Ainda não há contatos para mostrar. Eles aparecem conforme a base é organizada e
            validada.
          </p>
        ) : (
          <ul className="grid gap-3 md:grid-cols-2 xl:grid-cols-3">
            {(regions.data?.rows ?? []).map((row) => (
              <li key={row.key} className="rounded-xl border border-border/70 p-4">
                <p className="text-sm font-medium">
                  {by === "ddd" ? `DDD ${row.key}` : regionLabel(by, row.key)}
                </p>
                <div className="mt-3 grid grid-cols-3 gap-3">
                  <Metric label="Contatos" value={row.contacts} />
                  <Metric label="Validados" value={row.validated} />
                  <Metric label="Nota média" value={row.averageScore} />
                  <Metric label="Disparados" value={row.dispatched} />
                  <Metric label="Responderam" value={row.replied} />
                  <Metric label="Compraram" value={row.bought} />
                </div>
              </li>
            ))}
          </ul>
        )}
      </div>
    </GlassCard>
  );
}

function Metric({ label, value }: { label: string; value: number }) {
  return (
    <div className="min-w-0">
      <p className="text-xs text-muted-foreground">{label}</p>
      <p className="text-lg font-semibold tabular-nums">{n(value)}</p>
    </div>
  );
}

function PairList({
  title,
  keyLabel,
  keyPlaceholder,
  rows,
  onChange,
  onAdd,
  onRemove,
}: {
  title: string;
  keyLabel: string;
  keyPlaceholder: string;
  rows: Array<{ key: string; weight: string }>;
  onChange: (index: number, patch: { key?: string; weight?: string }) => void;
  onAdd: () => void;
  onRemove: (index: number) => void;
}) {
  return (
    <div className="space-y-2">
      <p className="text-sm font-medium">{title}</p>
      {rows.map((row, index) => (
        <div key={index} className="grid grid-cols-[1fr_1fr_auto] items-end gap-3 sm:max-w-md">
          <div className="space-y-2">
            <Label className="text-xs text-muted-foreground">{keyLabel}</Label>
            <Input
              aria-label={`${keyLabel} ${index + 1}`}
              placeholder={keyPlaceholder}
              value={row.key}
              onChange={(e) => onChange(index, { key: e.target.value })}
            />
          </div>
          <div className="space-y-2">
            <Label className="text-xs text-muted-foreground">Peso</Label>
            <Input
              aria-label={`Peso de ${keyLabel} ${index + 1}`}
              inputMode="numeric"
              placeholder="0"
              value={row.weight}
              onChange={(e) => onChange(index, { weight: e.target.value })}
            />
          </div>
          <Button
            variant="ghost"
            size="icon"
            className="size-11"
            aria-label={`Tirar ${keyLabel} ${index + 1}`}
            onClick={() => onRemove(index)}
          >
            <Trash2 aria-hidden="true" />
          </Button>
        </div>
      ))}
      <Button variant="outline" className="min-h-11" onClick={onAdd}>
        <Plus aria-hidden="true" />
        Adicionar
      </Button>
    </div>
  );
}
