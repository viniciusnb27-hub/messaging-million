import { useRef, useState } from "react";
import { UsersRound } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Checkbox } from "@/components/ui/checkbox";
import { Input } from "@/components/ui/input";
import {
  Dialog,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Label } from "@/components/ui/label";
import { useEvaV11Runtime } from "@/hooks/useEvaV11Runtime";
import { hasEvaV11Flag } from "@/lib/eva/v11/runtime";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  describeRevendaError,
  useRevendaTeamCandidates,
  useSetRevendaTeamMember,
} from "@/lib/eva/revenda-client";
import {
  cadastroCompletoDesligado,
  descreverErroFranquia,
  FLAG_FRANQUIA_SUPERVISOR_CADASTRA_VENDEDOR,
  TIPO_CONTRATO_FRANQUIA,
  useCadastrarMembroFranquia,
  useConvidarVendedorFranquia,
  type FranquiaPapelMembro,
  type FranquiaTipoContrato,
} from "@/lib/eva/franquia-client";
import { WORK_MODES, WORK_MODE_LABEL, type WorkMode } from "@/lib/eva/vender/contract";

/**
 * Cadastro completo de um membro da equipe da franquia: pessoa, papel (vendedor ou
 * supervisor, que também vende), tipo de contrato (CLT ou indicador PJ/MEI) e se
 * está disponível para receber leads da EVA. Usado pelo dono (Gestão → Revendas)
 * e pelo supervisor da franquia (Equipe). O login é criado antes, em Usuários.
 * Enquanto eva.franquia_equipe estiver desligada, um vendedor CLT/MEI ainda entra
 * pelo caminho antigo; supervisor, PJ e disponibilidade esperam a flag.
 * F50-U: o supervisor também pode "Cadastrar vendedor novo" (nome, e-mail, celular e
 * contrato). O servidor confere tudo e só aceita com eva.franquia_supervisor_cadastra_vendedor
 * ligada; a pessoa recebe o convite de primeiro acesso e cria a própria senha.
 */
export function RevendaAddSellerDialog({
  empresaId,
  businessUnitId,
  revendaName,
  actor,
}: {
  empresaId?: string | null;
  businessUnitId: string;
  revendaName: string;
  actor: "owner" | "leader";
}) {
  const [open, setOpen] = useState(false);
  const [sellerUserId, setSellerUserId] = useState("");
  const [papel, setPapel] = useState<FranquiaPapelMembro>("vendedor");
  const [contractType, setContractType] = useState<FranquiaTipoContrato | "">("");
  const [workMode, setWorkMode] = useState<WorkMode | "">("");
  const [disponivel, setDisponivel] = useState(true);
  const [error, setError] = useState<string | null>(null);
  const [mode, setMode] = useState<"existing" | "new">("existing");
  const [newName, setNewName] = useState("");
  const [newEmail, setNewEmail] = useState("");
  const [newPhone, setNewPhone] = useState("");
  const [notice, setNotice] = useState<string | null>(null);
  const convidar = useConvidarVendedorFranquia();
  const runtime = useEvaV11Runtime();
  // A flag só esconde o botão; quem decide é o servidor (edge + RPC), que recusa com ela desligada.
  const canInvite =
    actor === "leader" && hasEvaV11Flag(runtime.data, FLAG_FRANQUIA_SUPERVISOR_CADASTRA_VENDEDOR);
  const creating = canInvite && mode === "new";
  const candidates = useRevendaTeamCandidates(empresaId, businessUnitId, open);
  const cadastrar = useCadastrarMembroFranquia();
  const setMember = useSetRevendaTeamMember();
  const key = useRef<{ payload: string; key: string } | null>(null);
  const pending = cadastrar.isPending || setMember.isPending || convidar.isPending;

  function reset() {
    key.current = null;
    setSellerUserId("");
    setPapel("vendedor");
    setContractType("");
    setWorkMode("");
    setDisponivel(true);
    setMode("existing");
    setNewName("");
    setNewEmail("");
    setNewPhone("");
    setOpen(false);
  }

  async function invite() {
    if (!empresaId) return setError("Empresa não encontrada. Atualize a tela.");
    if (newName.trim().length < 3) return setError("Informe o nome do vendedor.");
    if (!/^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(newEmail.trim())) {
      return setError("Informe um e-mail válido.");
    }
    if (newPhone.replace(/\D/g, "").length < 10) {
      return setError("Informe o celular (WhatsApp) com DDD.");
    }
    if (!contractType) return setError("Escolha o tipo de contrato: MEI, PJ ou CLT.");
    setError(null);
    setNotice(null);
    try {
      const result = await convidar.mutateAsync({
        empresaId,
        businessUnitId,
        nome: newName.trim(),
        email: newEmail.trim(),
        celular: newPhone,
        tipoContrato: contractType,
      });
      if (result.status === "neutral" || result.status === "already") {
        return setError(result.message);
      }
      reset();
      setNotice(result.status === "submitted" ? result.message : "Vendedor incluído na equipe.");
    } catch (cause) {
      setError(cause instanceof Error ? cause.message : "Não foi possível cadastrar o vendedor.");
    }
  }

  async function add() {
    if (!empresaId || !sellerUserId) return setError("Escolha a pessoa.");
    if (!contractType) return setError("Escolha o tipo de contrato: CLT, PJ ou MEI.");
    setError(null);
    const motivo =
      actor === "owner"
        ? `Diretoria cadastrou ${papel} na franquia ${revendaName}`
        : `Supervisor da franquia cadastrou ${papel} em ${revendaName}`;
    try {
      await cadastrar.mutateAsync({
        empresaId,
        businessUnitId,
        userId: sellerUserId,
        papel,
        tipoContrato: contractType,
        disponivel,
        ativo: true,
        motivo,
        workMode: workMode || null,
      });
      reset();
      return;
    } catch (cause) {
      if (!cadastroCompletoDesligado(cause)) return setError(descreverErroFranquia(cause));
      if (papel !== "vendedor" || contractType === "PJ") {
        return setError(descreverErroFranquia(cause));
      }
    }
    // Caminho antigo (flag desligada): vendedor CLT ou MEI, sem disponibilidade.
    const payload = `${sellerUserId}:${contractType}`;
    if (key.current?.payload !== payload) key.current = { payload, key: crypto.randomUUID() };
    try {
      await setMember.mutateAsync({
        empresaId,
        businessUnitId,
        sellerUserId,
        active: true,
        contractType: contractType as "CLT" | "MEI",
        reason:
          actor === "owner"
            ? `Dono incluiu o vendedor na revenda ${revendaName}`
            : `Gestão da franquia incluiu o vendedor em ${revendaName}`,
        idempotencyKey: key.current.key,
      });
      reset();
    } catch (cause) {
      setError(describeRevendaError(cause));
    }
  }

  return (
    <>
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogTrigger asChild>
          <Button variant="outline" size="sm">
            <UsersRound className="mr-2 size-4" aria-hidden="true" />
            Adicionar à equipe
          </Button>
        </DialogTrigger>
        <DialogContent>
          <DialogHeader>
            <DialogTitle>Adicionar à equipe de {revendaName}</DialogTitle>
            <DialogDescription>
              Na franquia só existem dois papéis: vendedor e supervisor (que também vende). Aparecem
              só pessoas já cadastradas e ativas na empresa que não estão em outra franquia. Quem
              ainda não tem acesso à EVA é cadastrado antes, em Usuários.
            </DialogDescription>
          </DialogHeader>
          {canInvite ? (
            <div className="flex flex-wrap gap-2" role="group" aria-label="Como adicionar">
              <Button
                type="button"
                size="sm"
                variant={mode === "existing" ? "default" : "outline"}
                aria-pressed={mode === "existing"}
                onClick={() => {
                  setMode("existing");
                  setError(null);
                }}
              >
                Escolher alguém já cadastrado
              </Button>
              <Button
                type="button"
                size="sm"
                variant={mode === "new" ? "default" : "outline"}
                aria-pressed={mode === "new"}
                onClick={() => {
                  setMode("new");
                  setError(null);
                }}
              >
                Cadastrar vendedor novo
              </Button>
            </div>
          ) : null}
          {creating ? (
            <div className="space-y-4">
              <p className="text-sm text-muted-foreground">
                Entra só como vendedor desta franquia. Ele recebe no e-mail o convite de primeiro
                acesso e cria a própria senha.
              </p>
              <div className="space-y-2">
                <Label htmlFor={`franquia-novo-nome-${businessUnitId}`}>Nome</Label>
                <Input
                  id={`franquia-novo-nome-${businessUnitId}`}
                  value={newName}
                  autoComplete="off"
                  onChange={(event) => setNewName(event.target.value)}
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor={`franquia-novo-email-${businessUnitId}`}>E-mail</Label>
                <Input
                  id={`franquia-novo-email-${businessUnitId}`}
                  type="email"
                  value={newEmail}
                  autoComplete="off"
                  onChange={(event) => setNewEmail(event.target.value)}
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor={`franquia-novo-celular-${businessUnitId}`}>
                  Celular (WhatsApp)
                </Label>
                <Input
                  id={`franquia-novo-celular-${businessUnitId}`}
                  type="tel"
                  inputMode="tel"
                  placeholder="(11) 91234-5678"
                  value={newPhone}
                  autoComplete="off"
                  onChange={(event) => setNewPhone(event.target.value)}
                />
              </div>
              <div className="space-y-2">
                <Label htmlFor={`franquia-novo-contrato-${businessUnitId}`}>Tipo de contrato</Label>
                <Select
                  value={contractType}
                  onValueChange={(value) => setContractType(value as FranquiaTipoContrato)}
                >
                  <SelectTrigger
                    id={`franquia-novo-contrato-${businessUnitId}`}
                    aria-label="Tipo de contrato do vendedor novo"
                  >
                    <SelectValue placeholder="MEI, PJ ou CLT" />
                  </SelectTrigger>
                  <SelectContent>
                    {(["MEI", "PJ", "CLT"] as const).map((type) => (
                      <SelectItem key={type} value={type}>
                        {TIPO_CONTRATO_FRANQUIA[type]}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
            </div>
          ) : candidates.isLoading ? (
            <p className="text-sm text-muted-foreground" role="status">
              Carregando pessoas…
            </p>
          ) : candidates.isError ? (
            <p className="text-sm text-destructive" role="alert">
              {describeRevendaError(candidates.error)}
            </p>
          ) : candidates.data?.length ? (
            <div className="space-y-4">
              <div className="space-y-2">
                <Label htmlFor={`revenda-seller-${businessUnitId}`}>Pessoa</Label>
                <Select value={sellerUserId} onValueChange={setSellerUserId}>
                  <SelectTrigger
                    id={`revenda-seller-${businessUnitId}`}
                    aria-label="Selecionar pessoa da equipe"
                  >
                    <SelectValue placeholder="Escolha a pessoa" />
                  </SelectTrigger>
                  <SelectContent>
                    {candidates.data.map((candidate) => (
                      <SelectItem key={candidate.userId} value={candidate.userId}>
                        {candidate.email
                          ? `${candidate.name} · ${candidate.email}`
                          : candidate.name}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label htmlFor={`revenda-papel-${businessUnitId}`}>Papel</Label>
                <Select
                  value={papel}
                  onValueChange={(value) => setPapel(value as FranquiaPapelMembro)}
                >
                  <SelectTrigger
                    id={`revenda-papel-${businessUnitId}`}
                    aria-label="Selecionar papel na franquia"
                  >
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    <SelectItem value="vendedor">Vendedor</SelectItem>
                    <SelectItem value="supervisor">Supervisor (também vende)</SelectItem>
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label htmlFor={`revenda-seller-type-${businessUnitId}`}>Tipo de contrato</Label>
                <Select
                  value={contractType}
                  onValueChange={(value) => setContractType(value as FranquiaTipoContrato)}
                >
                  <SelectTrigger
                    id={`revenda-seller-type-${businessUnitId}`}
                    aria-label="Selecionar tipo de contrato"
                  >
                    <SelectValue placeholder="CLT, PJ ou MEI" />
                  </SelectTrigger>
                  <SelectContent>
                    {(["CLT", "PJ", "MEI"] as const).map((type) => (
                      <SelectItem key={type} value={type}>
                        {TIPO_CONTRATO_FRANQUIA[type]}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label htmlFor={`revenda-modalidade-${businessUnitId}`}>Modalidade</Label>
                <Select value={workMode} onValueChange={(value) => setWorkMode(value as WorkMode)}>
                  <SelectTrigger
                    id={`revenda-modalidade-${businessUnitId}`}
                    aria-label="Selecionar modalidade de trabalho"
                  >
                    <SelectValue placeholder="Interno, home office ou externo" />
                  </SelectTrigger>
                  <SelectContent>
                    {WORK_MODES.map((mode) => (
                      <SelectItem key={mode} value={mode}>
                        {WORK_MODE_LABEL[mode]}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="flex items-start gap-2">
                <Checkbox
                  id={`revenda-disponivel-${businessUnitId}`}
                  checked={disponivel}
                  onCheckedChange={(value) => setDisponivel(value === true)}
                />
                <Label htmlFor={`revenda-disponivel-${businessUnitId}`} className="leading-snug">
                  Disponível para receber leads da EVA (só em horário comercial)
                </Label>
              </div>
            </div>
          ) : (
            <p className="text-sm text-muted-foreground">
              {canInvite
                ? 'Ninguém disponível. Use "Cadastrar vendedor novo" para convidar o vendedor.'
                : "Ninguém disponível. Cadastre antes o usuário com o papel Vendedor e inclua na empresa."}
            </p>
          )}
          {error ? (
            <p role="alert" className="text-sm text-destructive">
              {error}
            </p>
          ) : null}
          <DialogFooter>
            {creating ? (
              <Button disabled={!contractType || pending} onClick={() => void invite()}>
                Cadastrar e enviar convite
              </Button>
            ) : (
              <Button
                disabled={!sellerUserId || !contractType || pending}
                onClick={() => void add()}
              >
                Adicionar à equipe
              </Button>
            )}
          </DialogFooter>
        </DialogContent>
      </Dialog>
      {notice ? (
        <p role="status" className="text-sm text-muted-foreground">
          {notice}
        </p>
      ) : null}
    </>
  );
}
