import { useState, type FormEvent } from "react";
import { Navigate } from "react-router-dom";
import { AlertTriangle, CheckCheck, Compass, Lightbulb, Plus } from "lucide-react";
import {
  DirectoriaPageHeader,
  EmptyDataState,
  ErrorDataState,
  KpiCard,
  KpiGrid,
  LoadingState,
} from "@/components/eva/ds";
import { GlassCard, StatusBadge } from "@/components/eva/primitives";
import { V11ReadModelLoading } from "@/components/eva/V11ReadModelState";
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
import { Textarea } from "@/components/ui/textarea";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import {
  BUSSOLA_KIND_LABEL,
  BUSSOLA_STATE_LABEL,
  BUSSOLA_STATUS_LABEL,
  BUSSOLA_TRIAGE_QUESTIONS,
  BUSSOLA_VISIBILITY_LABEL,
  FLAG_BUSSOLA,
  bussolaConfirmMissing,
  bussolaErrorMessage,
  bussolaTriageComplete,
  useBussolaArchive,
  useBussolaConfirm,
  useBussolaCreate,
  useBussolaList,
  useBussolaSetState,
  useBussolaTriage,
  type BussolaFilters,
  type BussolaKind,
  type BussolaList,
  type BussolaRecord,
  type BussolaStatus,
  type BussolaTriageAnswers,
  type BussolaTriageDecision,
  type BussolaVisibility,
} from "@/lib/eva/bussola";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";

const ALL = "all";
const KINDS = Object.keys(BUSSOLA_KIND_LABEL) as BussolaKind[];
const STATUSES = Object.keys(BUSSOLA_STATUS_LABEL) as BussolaStatus[];
const STATUS_TONE = {
  proposed: "warning",
  active: "success",
  superseded: "neutral",
  archived: "neutral",
} as const;

function formatDate(value: string | null) {
  if (!value) return null;
  const [year, month, day] = value.slice(0, 10).split("-");
  return `${day}/${month}/${year}`;
}

function SelectField({
  label,
  value,
  onChange,
  options,
}: {
  label: string;
  value: string;
  onChange: (value: string) => void;
  options: { value: string; label: string }[];
}) {
  return (
    <div className="grid min-w-0 gap-1.5">
      <Label>{label}</Label>
      <Select value={value} onValueChange={onChange}>
        <SelectTrigger className="h-11" aria-label={label}>
          <SelectValue />
        </SelectTrigger>
        <SelectContent>
          {options.map((option) => (
            <SelectItem key={option.value} value={option.value}>
              {option.label}
            </SelectItem>
          ))}
        </SelectContent>
      </Select>
    </div>
  );
}

function QuickIdea({ empresaId }: { empresaId: string }) {
  const create = useBussolaCreate(empresaId);
  const [title, setTitle] = useState("");

  function submit(event: FormEvent) {
    event.preventDefault();
    if (title.trim().length < 3) return;
    create.mutate({ kind: "idea", title: title.trim() }, { onSuccess: () => setTitle("") });
  }

  return (
    <GlassCard className="p-4 sm:p-6">
      <form onSubmit={submit} className="flex flex-col gap-3 sm:flex-row sm:items-end">
        <div className="grid min-w-0 flex-1 gap-1.5">
          <Label htmlFor="bussola-idea">Registrar uma ideia</Label>
          <Input
            id="bussola-idea"
            className="h-11"
            value={title}
            maxLength={200}
            onChange={(event) => setTitle(event.target.value)}
            placeholder="Escreva e siga em frente. Isso não vira compromisso."
          />
        </div>
        <Button type="submit" className="h-11" disabled={create.isPending}>
          <Lightbulb aria-hidden="true" />
          Guardar ideia
        </Button>
      </form>
      {create.isError ? (
        <p className="mt-2 text-sm text-destructive">{bussolaErrorMessage(create.error)}</p>
      ) : null}
    </GlassCard>
  );
}

function NewRecordDialog({
  empresaId,
  data,
  open,
  onClose,
}: {
  empresaId: string;
  data: BussolaList | undefined;
  open: boolean;
  onClose: () => void;
}) {
  const create = useBussolaCreate(empresaId);
  const [kind, setKind] = useState<BussolaKind>("pending");
  const [title, setTitle] = useState("");
  const [body, setBody] = useState("");
  const [source, setSource] = useState("");
  const [visibility, setVisibility] = useState<BussolaVisibility>("board");
  const visibilities = (Object.keys(BUSSOLA_VISIBILITY_LABEL) as BussolaVisibility[]).filter(
    (value) => value !== "owner" || data?.accessLevel === "owner",
  );

  function submit(event: FormEvent) {
    event.preventDefault();
    create.mutate(
      { kind, title: title.trim(), body, source, visibility },
      {
        onSuccess: () => {
          setTitle("");
          setBody("");
          setSource("");
          onClose();
        },
      },
    );
  }

  return (
    <Dialog open={open} onOpenChange={(next) => !next && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Novo registro</DialogTitle>
          <DialogDescription>Ele nasce proposto. Só vale depois de confirmado.</DialogDescription>
        </DialogHeader>
        <form onSubmit={submit} className="grid gap-4">
          <SelectField
            label="Tipo"
            value={kind}
            onChange={(value) => setKind(value as BussolaKind)}
            options={KINDS.map((value) => ({ value, label: BUSSOLA_KIND_LABEL[value] }))}
          />
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-title">Título</Label>
            <Input
              id="bussola-title"
              className="h-11"
              required
              minLength={3}
              maxLength={200}
              value={title}
              onChange={(event) => setTitle(event.target.value)}
            />
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-body">Detalhes</Label>
            <Textarea
              id="bussola-body"
              maxLength={8000}
              value={body}
              onChange={(event) => setBody(event.target.value)}
            />
          </div>
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-source">Fonte</Label>
            <Input
              id="bussola-source"
              className="h-11"
              maxLength={1000}
              value={source}
              onChange={(event) => setSource(event.target.value)}
            />
          </div>
          <SelectField
            label="Quem pode ver"
            value={visibility}
            onChange={(value) => setVisibility(value as BussolaVisibility)}
            options={visibilities.map((value) => ({
              value,
              label: BUSSOLA_VISIBILITY_LABEL[value],
            }))}
          />
          {create.isError ? (
            <p className="text-sm text-destructive">{bussolaErrorMessage(create.error)}</p>
          ) : null}
          <DialogFooter>
            <Button type="submit" className="h-11" disabled={create.isPending}>
              Salvar como proposto
            </Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  );
}

function ConfirmDialog({
  empresaId,
  record,
  people,
  onClose,
}: {
  empresaId: string;
  record: BussolaRecord;
  people: BussolaList["people"];
  onClose: () => void;
}) {
  const confirm = useBussolaConfirm(empresaId);
  const [source, setSource] = useState(record.source ?? "");
  const [owner, setOwner] = useState(record.ownerUserId ?? "");
  const [dueOn, setDueOn] = useState(record.dueOn ?? "");
  const missing = bussolaConfirmMissing(record, { source, owner, dueOn });

  return (
    <Dialog open onOpenChange={(next) => !next && onClose()}>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>Confirmar registro</DialogTitle>
          <DialogDescription>{record.title}</DialogDescription>
        </DialogHeader>
        <div className="grid gap-4">
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-confirm-source">Fonte</Label>
            <Input
              id="bussola-confirm-source"
              className="h-11"
              value={source}
              onChange={(event) => setSource(event.target.value)}
            />
          </div>
          {record.kind === "pending" ? (
            <>
              <SelectField
                label="Responsável"
                value={owner}
                onChange={setOwner}
                options={people.map((person) => ({
                  value: person.id,
                  label: person.name ?? "Sem nome",
                }))}
              />
              <div className="grid gap-1.5">
                <Label htmlFor="bussola-confirm-due">Prazo</Label>
                <Input
                  id="bussola-confirm-due"
                  className="h-11"
                  type="date"
                  value={dueOn}
                  onChange={(event) => setDueOn(event.target.value)}
                />
              </div>
            </>
          ) : null}
          {missing.length > 0 ? (
            <p className="text-sm text-muted-foreground">Falta informar: {missing.join(", ")}.</p>
          ) : null}
          {confirm.isError ? (
            <p className="text-sm text-destructive">{bussolaErrorMessage(confirm.error)}</p>
          ) : null}
        </div>
        <DialogFooter>
          <Button
            className="h-11"
            disabled={missing.length > 0 || confirm.isPending}
            onClick={() =>
              confirm.mutate(
                { id: record.id, source, owner: owner || undefined, dueOn },
                { onSuccess: onClose },
              )
            }
          >
            Confirmar
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function TriageDialog({
  empresaId,
  record,
  onClose,
}: {
  empresaId: string;
  record: BussolaRecord;
  onClose: () => void;
}) {
  const triage = useBussolaTriage(empresaId);
  const [decision, setDecision] = useState<BussolaTriageDecision>("after_gate");
  const [reason, setReason] = useState("");
  const [answers, setAnswers] = useState<Partial<BussolaTriageAnswers>>({});
  const complete = bussolaTriageComplete(reason, answers);

  return (
    <Dialog open onOpenChange={(next) => !next && onClose()}>
      <DialogContent className="max-h-[90vh] overflow-y-auto">
        <DialogHeader>
          <DialogTitle>Triagem da ideia</DialogTitle>
          <DialogDescription>{record.title}</DialogDescription>
        </DialogHeader>
        <div className="grid gap-4">
          {BUSSOLA_TRIAGE_QUESTIONS.map((question) => (
            <div key={question.key} className="grid gap-1.5">
              <Label htmlFor={`bussola-triage-${question.key}`}>{question.label}</Label>
              <Input
                id={`bussola-triage-${question.key}`}
                className="h-11"
                value={answers[question.key] ?? ""}
                onChange={(event) =>
                  setAnswers((current) => ({ ...current, [question.key]: event.target.value }))
                }
              />
            </div>
          ))}
          <SelectField
            label="Decisão"
            value={decision}
            onChange={(value) => setDecision(value as BussolaTriageDecision)}
            options={(["now", "after_gate", "no"] as const).map((value) => ({
              value,
              label: BUSSOLA_STATE_LABEL[value],
            }))}
          />
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-triage-reason">Motivo</Label>
            <Textarea
              id="bussola-triage-reason"
              value={reason}
              onChange={(event) => setReason(event.target.value)}
            />
          </div>
          {triage.isError ? (
            <p className="text-sm text-destructive">{bussolaErrorMessage(triage.error)}</p>
          ) : null}
        </div>
        <DialogFooter>
          <Button
            className="h-11"
            disabled={!complete || triage.isPending}
            onClick={() =>
              triage.mutate(
                {
                  id: record.id,
                  decision,
                  reason,
                  answers: answers as BussolaTriageAnswers,
                },
                { onSuccess: onClose },
              )
            }
          >
            Registrar decisão
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>
  );
}

function RecordCard({
  record,
  empresaId,
  onConfirm,
  onTriage,
}: {
  record: BussolaRecord;
  empresaId: string;
  onConfirm: () => void;
  onTriage: () => void;
}) {
  const setState = useBussolaSetState(empresaId);
  const archive = useBussolaArchive(empresaId);
  const canTriage = record.kind === "idea" && record.state === "new";
  const canConfirm = record.status === "proposed" && record.kind !== "idea";
  const canFinish =
    record.kind === "pending" && record.status === "active" && record.state !== "done";
  const details = [
    record.ownerName ? `Responsável: ${record.ownerName}` : null,
    record.dueOn ? `Prazo: ${formatDate(record.dueOn)}` : null,
    record.source ? `Fonte: ${record.source}` : null,
    record.confirmedByName ? `Confirmado por ${record.confirmedByName}` : null,
    record.reviewOn ? `Revisar em ${formatDate(record.reviewOn)}` : null,
  ].filter(Boolean);

  return (
    <GlassCard className="p-4 sm:p-6">
      <div className="flex flex-wrap items-center gap-2">
        <StatusBadge tone="info">{BUSSOLA_KIND_LABEL[record.kind]}</StatusBadge>
        <StatusBadge tone={STATUS_TONE[record.status]}>
          {BUSSOLA_STATUS_LABEL[record.status]}
        </StatusBadge>
        {record.state ? (
          <StatusBadge>{BUSSOLA_STATE_LABEL[record.state] ?? record.state}</StatusBadge>
        ) : null}
        {record.visibility === "owner" ? <StatusBadge tone="warning">Só o dono</StatusBadge> : null}
        {record.authorKind === "ai" ? <StatusBadge>Sugerido pela IA</StatusBadge> : null}
      </div>
      <h3 className="mt-3 font-semibold">{record.title}</h3>
      {record.body ? (
        <p className="mt-1 whitespace-pre-wrap text-sm text-muted-foreground">{record.body}</p>
      ) : null}
      {record.stateReason ? (
        <p className="mt-1 text-sm text-muted-foreground">Motivo: {record.stateReason}</p>
      ) : null}
      {details.length > 0 ? (
        <p className="mt-2 text-xs text-muted-foreground">{details.join(" · ")}</p>
      ) : null}
      <div className="mt-3 flex flex-wrap gap-2">
        {canConfirm ? (
          <Button size="sm" className="min-h-11" onClick={onConfirm}>
            Confirmar
          </Button>
        ) : null}
        {canTriage ? (
          <Button size="sm" className="min-h-11" onClick={onTriage}>
            Fazer triagem
          </Button>
        ) : null}
        {canFinish ? (
          <Button
            size="sm"
            variant="outline"
            className="min-h-11"
            disabled={setState.isPending}
            onClick={() => setState.mutate({ id: record.id, state: "done" })}
          >
            Marcar como feita
          </Button>
        ) : null}
        {record.status === "proposed" ? (
          <Button
            size="sm"
            variant="ghost"
            className="min-h-11"
            disabled={archive.isPending}
            onClick={() => archive.mutate({ id: record.id, reason: "Descartado na revisão" })}
          >
            Descartar
          </Button>
        ) : null}
      </div>
    </GlassCard>
  );
}

function BussolaContent({ empresaId }: { empresaId: string }) {
  const [kind, setKind] = useState(ALL);
  const [status, setStatus] = useState(ALL);
  const [owner, setOwner] = useState(ALL);
  const [overdue, setOverdue] = useState(false);
  const [search, setSearch] = useState("");
  const [creating, setCreating] = useState(false);
  const [confirming, setConfirming] = useState<BussolaRecord | null>(null);
  const [triaging, setTriaging] = useState<BussolaRecord | null>(null);

  const filters: BussolaFilters = {
    kind: kind === ALL ? undefined : (kind as BussolaKind),
    status: status === ALL ? undefined : (status as BussolaStatus),
    owner: owner === ALL ? undefined : owner,
    overdue,
    search,
  };
  const query = useBussolaList(empresaId, filters);
  const data = query.data;
  const people = Array.isArray(data?.people) ? data.people : [];

  return (
    <div className="space-y-6">
      <DirectoriaPageHeader
        title="Bússola"
        description="O que é verdade, o que decidimos e o que falta para chegar à meta."
        actions={
          <Button className="h-11" onClick={() => setCreating(true)}>
            <Plus aria-hidden="true" />
            Novo registro
          </Button>
        }
      />

      <KpiGrid>
        <KpiCard
          label="Pendências abertas"
          value={data?.counts?.openPendencies ?? 0}
          icon={Compass}
        />
        <KpiCard
          label="Vencidas"
          value={data?.counts?.overdue ?? 0}
          icon={AlertTriangle}
          tone={data?.counts?.overdue ? "danger" : "neutral"}
        />
        <KpiCard label="A confirmar" value={data?.counts?.proposed ?? 0} icon={CheckCheck} />
        <KpiCard
          label="Ideias para triagem"
          value={data?.counts?.ideasToTriage ?? 0}
          icon={Lightbulb}
        />
      </KpiGrid>

      <QuickIdea empresaId={empresaId} />

      <GlassCard className="p-4 sm:p-6">
        <div className="grid gap-4 sm:grid-cols-2 xl:grid-cols-5">
          <SelectField
            label="Tipo"
            value={kind}
            onChange={setKind}
            options={[
              { value: ALL, label: "Todos" },
              ...KINDS.map((value) => ({ value, label: BUSSOLA_KIND_LABEL[value] })),
            ]}
          />
          <SelectField
            label="Status"
            value={status}
            onChange={setStatus}
            options={[
              { value: ALL, label: "Propostos e vigentes" },
              ...STATUSES.map((value) => ({ value, label: BUSSOLA_STATUS_LABEL[value] })),
            ]}
          />
          <SelectField
            label="Responsável"
            value={owner}
            onChange={setOwner}
            options={[
              { value: ALL, label: "Todos" },
              ...people.map((person) => ({ value: person.id, label: person.name ?? "Sem nome" })),
            ]}
          />
          <div className="grid gap-1.5">
            <Label htmlFor="bussola-search">Buscar</Label>
            <Input
              id="bussola-search"
              className="h-11"
              value={search}
              onChange={(event) => setSearch(event.target.value)}
            />
          </div>
          <div className="flex items-center gap-2 self-end pb-2">
            <Switch id="bussola-overdue" checked={overdue} onCheckedChange={setOverdue} />
            <Label htmlFor="bussola-overdue">Só vencidas</Label>
          </div>
        </div>
      </GlassCard>

      {query.isLoading ? (
        <LoadingState rows={3} label="Carregando a Bússola" />
      ) : query.isError ? (
        <ErrorDataState
          message={bussolaErrorMessage(query.error)}
          onRetry={() => void query.refetch()}
        />
      ) : data?.items?.length ? (
        <div className="grid gap-4">
          {data.items.map((record) => (
            <RecordCard
              key={record.id}
              record={record}
              empresaId={empresaId}
              onConfirm={() => setConfirming(record)}
              onTriage={() => setTriaging(record)}
            />
          ))}
        </div>
      ) : (
        <EmptyDataState
          title="Nada encontrado"
          description="Mude os filtros ou crie o primeiro registro."
        />
      )}

      <NewRecordDialog
        empresaId={empresaId}
        data={data}
        open={creating}
        onClose={() => setCreating(false)}
      />
      {confirming ? (
        <ConfirmDialog
          empresaId={empresaId}
          record={confirming}
          people={people}
          onClose={() => setConfirming(null)}
        />
      ) : null}
      {triaging ? (
        <TriageDialog empresaId={empresaId} record={triaging} onClose={() => setTriaging(null)} />
      ) : null}
    </div>
  );
}

export default function BussolaV11Page() {
  const runtime = useEvaV11Runtime();
  if (runtime.isLoading) return <V11ReadModelLoading />;
  if (!hasEvaV11Flag(runtime.data, FLAG_BUSSOLA)) return <Navigate to="/gestao" replace />;
  const empresaId = runtime.data?.empresaId;
  if (!empresaId) return <Navigate to="/gestao" replace />;
  return <BussolaContent empresaId={empresaId} />;
}
