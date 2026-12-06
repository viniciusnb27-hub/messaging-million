import { useCallback, useEffect, useState } from "react";
import { toast } from "sonner";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Card, CardContent, CardHeader, CardTitle } from "@/components/ui/card";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import {
  fetchOfficialOverview,
  formatCost,
  OFFICIAL_PURPOSE_LABELS,
  OFFICIAL_PURPOSES,
  registerOfficialNumber,
  setOfficialBm,
  setOfficialPurposes,
  syncOfficialTemplates,
  TEMPLATE_CATEGORY_LABELS,
  TEMPLATE_STATUS_LABELS,
  TEMPLATE_STATUS_TONE,
  type OfficialNumber,
  type OfficialOverview,
  type OfficialPurpose,
} from "@/lib/eva/whatsapp-official-client";
import { describeError } from "@/lib/eva/conversation-errors";

const toneClass: Record<string, string> = {
  neutral: "bg-muted text-muted-foreground",
  warning: "bg-warning/10 text-warning",
  success: "bg-success/10 text-success",
  danger: "bg-destructive/10 text-destructive",
};

function PurposeChecks({
  idPrefix,
  value,
  disabled,
  onChange,
}: {
  idPrefix: string;
  value: OfficialPurpose[];
  disabled: boolean;
  onChange: (next: OfficialPurpose[]) => void;
}) {
  return (
    <div className="flex flex-wrap gap-4">
      {OFFICIAL_PURPOSES.map((purpose) => (
        <label
          key={purpose}
          htmlFor={`${idPrefix}-${purpose}`}
          className="flex min-h-11 items-center gap-2 text-sm"
        >
          <Checkbox
            id={`${idPrefix}-${purpose}`}
            checked={value.includes(purpose)}
            disabled={disabled}
            onCheckedChange={(checked) =>
              onChange(
                checked === true
                  ? [...value.filter((item) => item !== purpose), purpose]
                  : value.filter((item) => item !== purpose),
              )
            }
          />
          {OFFICIAL_PURPOSE_LABELS[purpose]}
        </label>
      ))}
    </div>
  );
}

function NumberRow({
  number,
  canManage,
  onSaved,
}: {
  number: OfficialNumber;
  canManage: boolean;
  onSaved: (overview: OfficialOverview) => void;
}) {
  const [purposes, setPurposes] = useState<OfficialPurpose[]>(number.purposes);
  const [bmKey, setBmKey] = useState(number.bmKey ?? "");
  const [reason, setReason] = useState("");
  const [saving, setSaving] = useState(false);
  const purposesChanged = [...purposes].sort().join() !== [...number.purposes].sort().join();
  const bmChanged = bmKey.trim().toLowerCase() !== (number.bmKey ?? "");
  const changed = purposesChanged || bmChanged;
  const inDispatch = number.purposes.includes("disparo");

  const save = async () => {
    if (purposes.length === 0) return toast.error("Escolha ao menos um uso.");
    if (!reason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSaving(true);
    try {
      let overview: OfficialOverview | null = null;
      if (bmChanged) {
        overview = await setOfficialBm({
          deviceId: number.deviceId,
          bmKey: bmKey,
          reason: reason.trim(),
        });
      }
      if (purposesChanged) {
        overview = await setOfficialPurposes({
          deviceId: number.deviceId,
          purposes,
          reason: reason.trim(),
        });
      }
      if (overview) onSaved(overview);
      setReason("");
      toast.success("Número oficial atualizado.");
    } catch (error) {
      toast.error(describeError(error, "Não foi possível salvar."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="space-y-3 rounded-md border p-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div className="min-w-0">
          <p className="truncate font-medium">{number.name}</p>
          <p className="text-sm text-muted-foreground">
            {number.displayPhoneNumber ?? "Telefone a confirmar"} · Phone Number ID{" "}
            {number.phoneNumberId}
          </p>
        </div>
        <div className="flex flex-wrap gap-2">
          {inDispatch && number.bmKey ? (
            <Badge className={toneClass.success}>No disparo · BM {number.bmKey}</Badge>
          ) : inDispatch ? (
            <Badge className={toneClass.warning}>Disparo sem BM informada</Badge>
          ) : (
            <Badge className={toneClass.neutral}>Fora do disparo em massa</Badge>
          )}
          {number.qualityRating ? (
            <Badge
              className={
                number.qualityRating === "GREEN"
                  ? toneClass.success
                  : number.qualityRating === "RED"
                    ? toneClass.danger
                    : toneClass.warning
              }
            >
              Qualidade {number.qualityRating}
            </Badge>
          ) : null}
        </div>
      </div>
      <PurposeChecks
        idPrefix={`official-${number.deviceId}`}
        value={purposes}
        disabled={!canManage}
        onChange={setPurposes}
      />
      <div className="space-y-2 sm:max-w-xs">
        <Label htmlFor={`official-bm-${number.deviceId}`}>BM (conta Meta do número)</Label>
        <Input
          id={`official-bm-${number.deviceId}`}
          value={bmKey}
          disabled={!canManage}
          onChange={(event) => setBmKey(event.target.value)}
          placeholder="Ex.: yatta"
        />
        <p className="text-sm text-muted-foreground">
          Mesmo nome cadastrado no Messaging Million. Necessário para o disparo de campanha.
        </p>
      </div>
      {canManage && changed ? (
        <div className="flex flex-wrap items-end gap-3">
          <div className="min-w-0 flex-1 space-y-2 sm:min-w-64">
            <Label htmlFor={`official-reason-${number.deviceId}`}>Motivo</Label>
            <Input
              id={`official-reason-${number.deviceId}`}
              value={reason}
              onChange={(event) => setReason(event.target.value)}
              placeholder="Ex.: número oficial passa a mandar cobrança"
            />
          </div>
          <Button onClick={() => void save()} disabled={saving} className="min-h-11">
            Salvar
          </Button>
        </div>
      ) : null}
    </div>
  );
}

function RegisterForm({
  empresaId,
  onSaved,
}: {
  empresaId: string;
  onSaved: (overview: OfficialOverview) => void;
}) {
  const [name, setName] = useState("WhatsApp oficial");
  const [phoneNumberId, setPhoneNumberId] = useState("");
  const [wabaId, setWabaId] = useState("");
  const [displayPhone, setDisplayPhone] = useState("");
  const [productKey, setProductKey] = useState("MOBIMEDICAL");
  const [purposes, setPurposes] = useState<OfficialPurpose[]>(["atendimento"]);
  const [reason, setReason] = useState("");
  const [saving, setSaving] = useState(false);

  const save = async () => {
    if (!/^\d{5,32}$/.test(phoneNumberId.trim()) || !/^\d{5,32}$/.test(wabaId.trim())) {
      return toast.error("Phone Number ID e WABA ID são só números (veja no Meta).");
    }
    if (purposes.length === 0) return toast.error("Escolha ao menos um uso.");
    if (!reason.trim()) return toast.error("Escreva o motivo (fica no histórico).");
    setSaving(true);
    try {
      onSaved(
        await registerOfficialNumber({
          empresaId,
          name: name.trim(),
          phoneNumberId,
          wabaId,
          displayPhoneNumber: displayPhone,
          purposes,
          productKey: productKey.trim() || null,
          reason: reason.trim(),
        }),
      );
      toast.success("Número oficial cadastrado.");
    } catch (error) {
      toast.error(describeError(error, "Não foi possível cadastrar."));
    } finally {
      setSaving(false);
    }
  };

  return (
    <div className="space-y-3 rounded-md border border-dashed p-3">
      <p className="text-sm font-medium">Cadastrar número oficial</p>
      <div className="grid gap-3 sm:grid-cols-2">
        <div className="space-y-2">
          <Label htmlFor="official-name">Nome</Label>
          <Input id="official-name" value={name} onChange={(e) => setName(e.target.value)} />
        </div>
        <div className="space-y-2">
          <Label htmlFor="official-display">Telefone (com DDI)</Label>
          <Input
            id="official-display"
            inputMode="tel"
            value={displayPhone}
            onChange={(e) => setDisplayPhone(e.target.value)}
            placeholder="55 11 99999-0000"
          />
        </div>
        <div className="space-y-2">
          <Label htmlFor="official-phone-id">Phone Number ID</Label>
          <Input
            id="official-phone-id"
            inputMode="numeric"
            value={phoneNumberId}
            onChange={(e) => setPhoneNumberId(e.target.value)}
          />
        </div>
        <div className="space-y-2">
          <Label htmlFor="official-waba-id">WABA ID</Label>
          <Input
            id="official-waba-id"
            inputMode="numeric"
            value={wabaId}
            onChange={(e) => setWabaId(e.target.value)}
          />
        </div>
        <div className="space-y-2">
          <Label htmlFor="official-product">Produto</Label>
          <Input
            id="official-product"
            value={productKey}
            onChange={(e) => setProductKey(e.target.value)}
            placeholder="MOBIMEDICAL"
          />
        </div>
        <div className="space-y-2">
          <Label htmlFor="official-register-reason">Motivo</Label>
          <Input
            id="official-register-reason"
            value={reason}
            onChange={(e) => setReason(e.target.value)}
            placeholder="Ex.: número oficial para atendimento"
          />
        </div>
      </div>
      <PurposeChecks
        idPrefix="official-new"
        value={purposes}
        disabled={false}
        onChange={setPurposes}
      />
      <Button onClick={() => void save()} disabled={saving} className="min-h-11 w-full sm:w-auto">
        Cadastrar
      </Button>
    </div>
  );
}

/** WhatsApp oficial (Cloud API da Meta) no plano de chips da Diretoria. */
export function WhatsAppOfficialCard({ empresaId }: { empresaId: string }) {
  const [overview, setOverview] = useState<OfficialOverview | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [syncing, setSyncing] = useState(false);

  const load = useCallback(async () => {
    try {
      setOverview(await fetchOfficialOverview(empresaId));
      setError(null);
    } catch (loadError) {
      setError(describeError(loadError, "Não foi possível ler."));
    }
  }, [empresaId]);

  useEffect(() => {
    void load();
  }, [load]);

  if (error) {
    return (
      <Card>
        <CardHeader>
          <CardTitle>WhatsApp oficial</CardTitle>
        </CardHeader>
        <CardContent>
          <p className="text-sm text-muted-foreground">{error}</p>
        </CardContent>
      </Card>
    );
  }
  if (!overview) return null;
  const canManage = overview.ownerCanManage;

  const sync = async () => {
    setSyncing(true);
    try {
      const synced = await syncOfficialTemplates(empresaId);
      await load();
      toast.success(`${synced} template(s) lidos da Meta.`);
    } catch (syncError) {
      toast.error(describeError(syncError, "Não foi possível sincronizar."));
    } finally {
      setSyncing(false);
    }
  };

  return (
    <Card>
      <CardHeader>
        <CardTitle className="flex flex-wrap items-center justify-between gap-2">
          <span>WhatsApp oficial (Meta)</span>
          <Badge className={overview.enabled ? toneClass.success : toneClass.neutral}>
            {overview.enabled ? "Ligado" : "Desligado (flag eva.whatsapp_cloud)"}
          </Badge>
        </CardTitle>
      </CardHeader>
      <CardContent className="space-y-6">
        <p className="text-sm text-muted-foreground">
          O disparo em massa continua nos chips (UAZAPI). O número oficial serve para atendimento,
          código de acesso (OTP) e cobrança. Até 24 horas depois da última mensagem do cliente sai
          texto livre; fora dessa janela, só template aprovado pela Meta. A conversa é a mesma do
          cliente nos chips.
        </p>

        <section className="space-y-3" aria-labelledby="official-numbers-title">
          <h3 id="official-numbers-title" className="text-sm font-semibold">
            Números oficiais
          </h3>
          {overview.numbers.length === 0 ? (
            <p className="text-sm text-muted-foreground">Nenhum número oficial cadastrado.</p>
          ) : (
            overview.numbers.map((number) => (
              <NumberRow
                key={number.deviceId}
                number={number}
                canManage={canManage}
                onSaved={setOverview}
              />
            ))
          )}
          {canManage ? <RegisterForm empresaId={empresaId} onSaved={setOverview} /> : null}
        </section>

        <section className="space-y-3" aria-labelledby="official-templates-title">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h3 id="official-templates-title" className="text-sm font-semibold">
              Templates aprovados (HSM)
            </h3>
            {canManage && overview.numbers.length > 0 ? (
              <Button
                variant="outline"
                className="min-h-11"
                onClick={() => void sync()}
                disabled={syncing || !overview.enabled}
              >
                Atualizar da Meta
              </Button>
            ) : null}
          </div>
          {overview.templates.length === 0 ? (
            <p className="text-sm text-muted-foreground">
              Nenhum template lido ainda. Crie os templates no WhatsApp Manager da Meta e clique em
              “Atualizar da Meta” com o número ligado.
            </p>
          ) : (
            <ul className="divide-y rounded-md border">
              {overview.templates.map((template) => (
                <li
                  key={`${template.name}:${template.language}`}
                  className="flex flex-col gap-1 p-3 sm:flex-row sm:items-start sm:justify-between"
                >
                  <div className="min-w-0">
                    <p className="break-all font-mono text-sm">{template.name}</p>
                    <p className="text-xs text-muted-foreground">
                      {TEMPLATE_CATEGORY_LABELS[template.category] ?? template.category} ·{" "}
                      {template.language} · {template.variablesCount} variável(is)
                    </p>
                    {template.bodyPreview ? (
                      <p className="mt-1 line-clamp-2 text-sm">{template.bodyPreview}</p>
                    ) : null}
                    {template.rejectedReason ? (
                      <p className="mt-1 text-xs text-destructive">
                        Motivo da recusa: {template.rejectedReason}
                      </p>
                    ) : null}
                  </div>
                  <Badge className={toneClass[TEMPLATE_STATUS_TONE[template.status] ?? "neutral"]}>
                    {TEMPLATE_STATUS_LABELS[template.status] ?? template.status}
                  </Badge>
                </li>
              ))}
            </ul>
          )}
        </section>

        <section className="space-y-2" aria-labelledby="official-costs-title">
          <h3 id="official-costs-title" className="text-sm font-semibold">
            Custo estimado (30 dias)
          </h3>
          {overview.numbers.length === 0 ? (
            <p className="text-sm text-muted-foreground">
              Ainda não há custo: nenhum número oficial está cadastrado.
            </p>
          ) : (
            <div className="grid grid-cols-2 gap-3 sm:grid-cols-4">
              <div className="rounded-md border p-3">
                <p className="text-xs text-muted-foreground">Total estimado</p>
                <p className="text-lg font-semibold">
                  {formatCost(overview.costs.estimatedTotal, overview.costs.currency)}
                </p>
              </div>
              <div className="rounded-md border p-3">
                <p className="text-xs text-muted-foreground">Conversas</p>
                <p className="text-lg font-semibold">{overview.costs.conversations}</p>
              </div>
              <div className="rounded-md border p-3">
                <p className="text-xs text-muted-foreground">Mensagens cobradas</p>
                <p className="text-lg font-semibold">{overview.costs.billableMessages}</p>
              </div>
              <div className="rounded-md border p-3">
                <p className="text-xs text-muted-foreground">Marketing</p>
                <p className="text-lg font-semibold">
                  {formatCost(overview.costs.byCategory.marketing, overview.costs.currency)}
                </p>
              </div>
            </div>
          )}
          <p className="text-xs text-muted-foreground">
            Estimativa pela tabela de preços da Meta (Brasil). A fatura da Meta é a fonte da
            verdade.
          </p>
        </section>
      </CardContent>
    </Card>
  );
}
