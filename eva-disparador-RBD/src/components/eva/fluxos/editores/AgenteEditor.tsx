import { useEffect, useState } from "react";
import { ExternalLink, Plus } from "lucide-react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Switch } from "@/components/ui/switch";
import { Textarea } from "@/components/ui/textarea";
import { evaRpc, rawRpc } from "@/integrations/supabase/rpc";
import { PAPEIS_AGENTE } from "@/lib/eva/fluxos/tipos-no";
import { AI_MODELS } from "@/lib/eva/agentes-unificados";
import { erroEmPortugues } from "@/lib/eva/fluxos/persistencia";
import { Aviso, Campo, classeSelect } from "./campo";
import type { EditorProps, OpcaoAgente } from "./tipos";

/** Modelo padrão do agente criado para um passo (decisão do dono). */
export const MODELO_PADRAO_DO_PASSO = "gpt-6-luna";

export const FUNCOES_DO_AGENTE = [
  {
    valor: "qualificar",
    rotulo: "Qualificar o lead",
    foco: "descobrir quem é o cliente, quantas vidas e o interesse",
  },
  {
    valor: "proposta",
    rotulo: "Montar a proposta",
    foco: "explicar o plano e montar a proposta com o preço da tabela",
  },
  {
    valor: "cobranca",
    rotulo: "Cobrança e pagamento",
    foco: "ajudar a pagar com educação, mandando o link já aberto",
  },
  {
    valor: "atendimento",
    rotulo: "Atendimento ao cliente",
    foco: "tirar dúvidas de quem já é cliente",
  },
  {
    valor: "retencao",
    rotulo: "Retenção e reativação",
    foco: "entender o motivo e oferecer a saída certa",
  },
  { valor: "outro", rotulo: "Outra função", foco: "cumprir o objetivo deste passo" },
] as const;

/** Prompt pré-preenchido pelo tipo de passo; a Diretoria ajusta antes de criar. */
export function promptPadraoDoPasso(passo: string, funcao: string, objetivo: string): string {
  const f = FUNCOES_DO_AGENTE.find((x) => x.valor === funcao) ?? FUNCOES_DO_AGENTE[5];
  return [
    `Você é um agente da MobiMedical que cuida só do passo "${passo || "do fluxo"}".`,
    `Seu foco: ${f.foco}.`,
    objetivo ? `Objetivo deste passo: ${objetivo}` : "",
    "Regras: fale em português do Brasil, com frases curtas e educadas; nunca invente preço, use só a tabela; se o cliente pedir para sair (SAIR), pare; se pedir uma pessoa, passe para o time humano; nunca cobre cortesia, degustação ou dependente.",
  ]
    .filter(Boolean)
    .join("\n");
}

export function AgenteEditor({
  config,
  onChange,
  erros,
  dados,
  empresaId,
  rotuloDoPasso,
  onAgenteCriado,
}: EditorProps) {
  const modoEva = config.modo === "eva";
  const papel = String(config.papel ?? "");
  const [previa, setPrevia] = useState<string | null>(null);
  useEffect(() => {
    if (!modoEva || !empresaId || !papel) {
      setPrevia(null);
      return;
    }
    let vivo = true;
    void (async () => {
      try {
        const { data, error } = await rawRpc("eva_agent_resolve_preview", {
          p_empresa: empresaId,
          p_papel: papel,
          p_porte: null,
          p_cnae: null,
        });
        const d = data as Record<string, unknown> | null;
        if (!vivo) return;
        if (error || !d) return setPrevia(null);
        const nome =
          (typeof d.agent_name === "string" && d.agent_name) ||
          dados.agentes.find((a) => a.id === d.agent_id)?.name ||
          "";
        setPrevia(
          d.source === "desligado"
            ? "Públicos está desligado: este passo seria pulado."
            : nome
              ? `Hoje a Eva escolheria: ${nome}${d.publico_nome ? ` (público ${String(d.publico_nome)})` : ""}.`
              : "Hoje nenhum agente atende este papel: o passo seria pulado.",
        );
      } catch {
        if (vivo) setPrevia(null);
      }
    })();
    return () => {
      vivo = false;
    };
  }, [modoEva, empresaId, papel, dados.agentes]);
  const agentId = String(config.agent_id ?? "");
  const agente = dados.agentes.find((a) => a.id === agentId);
  const prompt = agente?.prompt_compiled?.trim() ?? "";
  const [criando, setCriando] = useState(false);
  const [nome, setNome] = useState("");
  const [funcao, setFuncao] = useState<string>("qualificar");
  const [textoPrompt, setTextoPrompt] = useState("");
  const [modelo, setModelo] = useState<string>(MODELO_PADRAO_DO_PASSO);
  const [voz, setVoz] = useState(false);
  const [salvando, setSalvando] = useState(false);
  const [erro, setErro] = useState<string | null>(null);

  const abrirCriacao = () => {
    setNome("");
    setFuncao("qualificar");
    setTextoPrompt(
      promptPadraoDoPasso(rotuloDoPasso ?? "", "qualificar", String(config.objetivo ?? "")),
    );
    setErro(null);
    setCriando(true);
  };

  const criar = async () => {
    if (!empresaId) {
      setErro("Não achei a empresa deste fluxo.");
      return;
    }
    setSalvando(true);
    setErro(null);
    try {
      const { data, error } = await evaRpc("eva_flow_agent_create", {
        p_empresa: empresaId,
        p_nome: nome,
        p_funcao: FUNCOES_DO_AGENTE.find((x) => x.valor === funcao)?.rotulo ?? funcao,
        p_prompt: textoPrompt,
        p_modelo: modelo,
        p_voz: voz,
      });
      if (error) throw new Error(error.message);
      const novo = data as { id: string; nome: string };
      const opcao: OpcaoAgente = {
        id: novo.id,
        name: novo.nome,
        type: "receptive",
        status: "inactive",
        prompt_compiled: textoPrompt,
      };
      onAgenteCriado?.(opcao);
      onChange({ ...config, agent_id: novo.id, agent_name: novo.nome });
      setCriando(false);
    } catch (e) {
      setErro(erroEmPortugues(e instanceof Error ? e.message : undefined));
    } finally {
      setSalvando(false);
    }
  };

  return (
    <div className="space-y-4">
      <Campo
        id="agente-modo"
        rotulo="Quem escolhe o agente"
        ajuda="Pela Eva: o agente vem do público do lead (tela Públicos), sem fixar um agente aqui."
      >
        <select
          id="agente-modo"
          className={classeSelect}
          value={modoEva ? "eva" : "fixo"}
          onChange={(e) =>
            onChange(
              e.target.value === "eva"
                ? { ...config, modo: "eva", papel: papel || "venda" }
                : { ...config, modo: "fixo" },
            )
          }
        >
          <option value="fixo">Agente fixo</option>
          <option value="eva">A EVA escolhe pelo público</option>
        </select>
      </Campo>
      {modoEva ? (
        <>
          <Campo id="agente-papel" rotulo="Papel do agente" erro={erros.papel}>
            <select
              id="agente-papel"
              className={classeSelect}
              value={papel}
              onChange={(e) => onChange({ ...config, papel: e.target.value })}
            >
              <option value="">Escolha o papel…</option>
              {PAPEIS_AGENTE.map((p) => (
                <option key={p.valor} value={p.valor}>
                  {p.rotulo}
                </option>
              ))}
            </select>
          </Campo>
          {previa ? <Aviso>{previa}</Aviso> : null}
        </>
      ) : null}
      {!modoEva ? (
        <>
          <Campo id="agente-id" rotulo="Agente deste passo" erro={erros.agent_id}>
            <select
              id="agente-id"
              className={classeSelect}
              value={agentId}
              onChange={(e) => {
                const escolhido = dados.agentes.find((a) => a.id === e.target.value);
                onChange({
                  ...config,
                  agent_id: e.target.value,
                  agent_name: escolhido?.name ?? "",
                });
              }}
            >
              <option value="">Escolha um agente…</option>
              {dados.agentes.map((a) => (
                <option key={a.id} value={a.id}>
                  {a.name}
                  {a.status !== "active" ? " (pausado)" : ""}
                </option>
              ))}
            </select>
          </Campo>
          {!criando ? (
            <Button type="button" variant="outline" size="sm" onClick={abrirCriacao}>
              <Plus className="mr-1 h-4 w-4" aria-hidden /> Criar agente para este passo
            </Button>
          ) : (
            <div className="space-y-3 rounded-md border p-3" data-testid="criar-agente-passo">
              <p className="text-sm font-medium">Novo agente para este passo</p>
              <Campo id="novo-agente-nome" rotulo="Nome">
                <Input
                  id="novo-agente-nome"
                  value={nome}
                  onChange={(e) => setNome(e.target.value)}
                />
              </Campo>
              <Campo id="novo-agente-funcao" rotulo="Função">
                <select
                  id="novo-agente-funcao"
                  className={classeSelect}
                  value={funcao}
                  onChange={(e) => {
                    setFuncao(e.target.value);
                    setTextoPrompt(
                      promptPadraoDoPasso(
                        rotuloDoPasso ?? "",
                        e.target.value,
                        String(config.objetivo ?? ""),
                      ),
                    );
                  }}
                >
                  {FUNCOES_DO_AGENTE.map((f) => (
                    <option key={f.valor} value={f.valor}>
                      {f.rotulo}
                    </option>
                  ))}
                </select>
              </Campo>
              <Campo
                id="novo-agente-prompt"
                rotulo="Prompt"
                ajuda="Já vem preenchido pelo tipo de passo. Ajuste à vontade."
              >
                <Textarea
                  id="novo-agente-prompt"
                  rows={6}
                  value={textoPrompt}
                  onChange={(e) => setTextoPrompt(e.target.value)}
                />
              </Campo>
              <Campo id="novo-agente-modelo" rotulo="Modelo de IA">
                <select
                  id="novo-agente-modelo"
                  className={classeSelect}
                  value={modelo}
                  onChange={(e) => setModelo(e.target.value)}
                >
                  {AI_MODELS.map((m) => (
                    <option key={m.value} value={m.value}>
                      {m.label}
                    </option>
                  ))}
                </select>
              </Campo>
              <div className="flex items-center justify-between gap-3">
                <label htmlFor="novo-agente-voz" className="text-sm">
                  Responder também em voz (ElevenLabs)
                </label>
                <Switch id="novo-agente-voz" checked={voz} onCheckedChange={setVoz} />
              </div>
              <Aviso>
                O agente nasce desativado e sem chip. Para ligar os chips e ativar, abra o editor do
                agente depois de criar. Nada é enviado antes disso.
              </Aviso>
              {erro ? (
                <p role="alert" className="text-xs text-destructive">
                  {erro}
                </p>
              ) : null}
              <div className="flex justify-end gap-2">
                <Button
                  type="button"
                  variant="outline"
                  size="sm"
                  onClick={() => setCriando(false)}
                  disabled={salvando}
                >
                  Cancelar
                </Button>
                <Button type="button" size="sm" onClick={() => void criar()} disabled={salvando}>
                  {salvando ? "Criando…" : "Criar e usar neste passo"}
                </Button>
              </div>
            </div>
          )}
          {dados.agentes.length === 0 && !criando ? (
            <Aviso>Nenhum agente criado ainda. Crie um para este passo acima.</Aviso>
          ) : null}
        </>
      ) : null}
      {!modoEva && agente ? (
        <div className="space-y-2 rounded-md border p-3">
          <div className="flex items-center justify-between gap-2">
            <p className="text-xs font-medium text-muted-foreground">Prompt do agente</p>
            <a
              className="inline-flex items-center gap-1 text-xs font-medium text-primary underline-offset-2 hover:underline"
              href={`/agents?agente=${encodeURIComponent(agente.id)}`}
              target="_blank"
              rel="noreferrer"
            >
              Abrir prompt do agente <ExternalLink className="h-3 w-3" aria-hidden />
            </a>
          </div>
          <p
            className="max-h-32 overflow-auto whitespace-pre-wrap text-xs text-muted-foreground"
            data-testid="agente-prompt"
          >
            {prompt
              ? prompt.length > 600
                ? `${prompt.slice(0, 600)}…`
                : prompt
              : "Este agente ainda não tem prompt."}
          </p>
        </div>
      ) : null}
      <Campo
        id="agente-objetivo"
        rotulo="Objetivo neste passo"
        erro={erros.objetivo}
        ajuda="Em uma frase: o que o agente deve conseguir nesta etapa. Ao passar para o próximo passo, a conversa segue com o agente dele, no mesmo histórico."
      >
        <Textarea
          id="agente-objetivo"
          rows={3}
          value={String(config.objetivo ?? "")}
          onChange={(e) => onChange({ ...config, objetivo: e.target.value })}
        />
      </Campo>
    </div>
  );
}
