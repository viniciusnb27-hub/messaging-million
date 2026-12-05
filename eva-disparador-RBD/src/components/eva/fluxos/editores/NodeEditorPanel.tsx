import { useEffect, useMemo, useState } from "react";
import { Loader2, X } from "lucide-react";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { supabase } from "@/integrations/supabase/client";
import { rawRpc } from "@/integrations/supabase/rpc";
import { carregarDadosEditor } from "@/lib/eva/fluxos/dados-editor";
import {
  ErroValidacao,
  lerConfigReal,
  salvarNo,
  type ClienteRpc,
} from "@/lib/eva/fluxos/persistencia";
import {
  ROTULO_TIPO_NO,
  aplicarPadroes,
  type Binding,
  type FlowGraph,
  type FlowNode,
  type TipoFluxo,
} from "@/lib/eva/fluxos/tipos-no";
import { validarNo } from "@/lib/eva/fluxos/validacao";
import { EDITORES_DE_NO } from "./registro";
import { DADOS_VAZIOS, type Config, type EditorDados, type RegistroEditores } from "./tipos";

export type FluxoDoEditor = { id: string; kind: TipoFluxo; empresaId: string };

export type NodeEditorPanelProps = {
  node: FlowNode;
  flow: FluxoDoEditor;
  graph: FlowGraph;
  /** Opções reais; se vier vazio o painel carrega sozinho. */
  dados?: EditorDados;
  cliente?: ClienteRpc;
  /** Celular: só visualiza. */
  somenteLeitura?: boolean;
  /** Ponto de extensão: a W2 pode trocar o editor de qualquer tipo. */
  editores?: Partial<RegistroEditores>;
  onSaved: (graph: FlowGraph) => void;
  onClose: () => void;
};

export function NodeEditorPanel({
  node,
  flow,
  graph,
  dados: dadosProp,
  cliente,
  somenteLeitura = false,
  editores,
  onSaved,
  onClose,
}: NodeEditorPanelProps) {
  const rpc: ClienteRpc = cliente ?? { rpc: rawRpc };
  const binding =
    flow.kind === "SISTEMA" ? (node.config.binding as Binding | undefined) : undefined;
  const [config, setConfig] = useState<Config>(aplicarPadroes(node.type, node.config));
  const [erros, setErros] = useState<Record<string, string>>({});
  const [dadosCarregados, setDadosCarregados] = useState<EditorDados>(DADOS_VAZIOS);
  const [carregando, setCarregando] = useState(Boolean(binding));
  const [salvando, setSalvando] = useState(false);
  const [mensagem, setMensagem] = useState<{ tom: "ok" | "erro"; texto: string } | null>(null);

  // Reinicia o rascunho ao trocar de nó.
  useEffect(() => {
    setConfig(aplicarPadroes(node.type, node.config));
    setErros({});
    setMensagem(null);
  }, [node.id, node.config]);

  useEffect(() => {
    if (dadosProp) return;
    let vivo = true;
    carregarDadosEditor(supabase as never, flow.empresaId)
      .then((d) => vivo && setDadosCarregados(d))
      .catch(() => undefined);
    return () => {
      vivo = false;
    };
  }, [dadosProp, flow.empresaId]);

  // Fluxo SISTEMA: mostra o valor que está valendo hoje na configuração real.
  useEffect(() => {
    if (!binding) {
      setCarregando(false);
      return;
    }
    let vivo = true;
    setCarregando(true);
    lerConfigReal(rpc, flow.empresaId, binding)
      .then((real) => vivo && setConfig((atual) => ({ ...atual, ...real })))
      .catch(
        () =>
          vivo &&
          setMensagem({
            tom: "erro",
            texto: "Não consegui ler o valor atual. O que você vê é o do desenho.",
          }),
      )
      .finally(() => vivo && setCarregando(false));
    return () => {
      vivo = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [node.id, flow.empresaId]);

  const Editor = useMemo(
    () => ({ ...EDITORES_DE_NO, ...editores })[node.type],
    [editores, node.type],
  );
  const dados = dadosProp ?? dadosCarregados;

  const salvar = async () => {
    const e = validarNo(node.type, config);
    setErros(e);
    if (Object.keys(e).length) {
      setMensagem({ tom: "erro", texto: Object.values(e)[0] });
      return;
    }
    setSalvando(true);
    setMensagem(null);
    try {
      const r = await salvarNo({
        cliente: rpc,
        empresaId: flow.empresaId,
        flowId: flow.id,
        kind: flow.kind,
        graph,
        nodeId: node.id,
        config,
      });
      setMensagem({
        tom: "ok",
        texto: r.gravouConfigReal
          ? "Salvo na configuração real e registrado nas versões."
          : "Rascunho salvo.",
      });
      onSaved(r.graph);
    } catch (err) {
      if (err instanceof ErroValidacao) setErros(err.erros);
      setMensagem({
        tom: "erro",
        texto: err instanceof Error ? err.message : "Não foi possível salvar.",
      });
    } finally {
      setSalvando(false);
    }
  };

  return (
    <aside
      aria-label={`Editar nó: ${node.label}`}
      className="flex h-full min-h-0 flex-col bg-background"
    >
      <header className="flex items-start justify-between gap-2 border-b px-4 py-3">
        <div className="min-w-0">
          <p className="text-xs text-muted-foreground">{ROTULO_TIPO_NO[node.type]}</p>
          <h2 className="truncate text-base font-semibold">{node.label}</h2>
          {binding ? (
            <Badge variant="secondary" className="mt-1">
              Configuração real do sistema
            </Badge>
          ) : null}
        </div>
        <Button
          type="button"
          variant="ghost"
          size="icon"
          aria-label="Fechar editor"
          onClick={onClose}
        >
          <X className="h-4 w-4" />
        </Button>
      </header>

      <div className="min-h-0 flex-1 overflow-y-auto px-4 py-4">
        {carregando ? (
          <p className="flex items-center gap-2 text-sm text-muted-foreground" role="status">
            <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> Carregando o valor atual…
          </p>
        ) : (
          <fieldset disabled={somenteLeitura || salvando} className="min-w-0 border-0 p-0">
            <Editor
              config={config}
              onChange={setConfig}
              erros={erros}
              dados={dados}
              binding={binding}
            />
          </fieldset>
        )}
      </div>

      <footer className="space-y-2 border-t px-4 py-3">
        {mensagem ? (
          <p
            role={mensagem.tom === "erro" ? "alert" : "status"}
            className={`text-xs ${mensagem.tom === "erro" ? "text-destructive" : "text-success"}`}
          >
            {mensagem.texto}
          </p>
        ) : null}
        {somenteLeitura ? (
          <p className="text-xs text-muted-foreground">
            No celular o fluxo só pode ser visto. Para editar, use o computador.
          </p>
        ) : (
          <div className="flex justify-end gap-2">
            <Button type="button" variant="outline" onClick={onClose} disabled={salvando}>
              Cancelar
            </Button>
            <Button type="button" onClick={() => void salvar()} disabled={salvando || carregando}>
              {salvando ? "Salvando…" : "Salvar"}
            </Button>
          </div>
        )}
      </footer>
    </aside>
  );
}
