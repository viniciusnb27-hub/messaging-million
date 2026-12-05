/**
 * Encaixe final das frentes de Fluxos (W6): liga o que cada frente entregou aos pontos de
 * extensão da tela do fluxograma.
 *  - Aba "Agentes" (W3): registra a tela unificada de agentes.
 *  - Painel lateral (W2): usa os editores por tipo de nó da W5, com a configuração real
 *    do sistema (follow-up, régua, textos) nos fluxos SISTEMA.
 * Importe este módulo uma vez, na página do fluxograma.
 */
import { useEffect, useMemo, useState } from "react";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { supabase } from "@/integrations/supabase/client";
import { rawRpc } from "@/integrations/supabase/rpc";
import { AgentesUnificados } from "./AgentesUnificados";
import { EDITORES_DE_NO } from "./editores/registro";
import { DADOS_VAZIOS, type EditorDados } from "./editores/tipos";
import { registerFluxosAgentesTab } from "./slots";
import { registerFluxoNodeEditor, type FluxoNodeEditorProps } from "./node-editors";
import { carregarDadosEditor } from "@/lib/eva/fluxos/dados-editor";
import {
  erroEmPortugues,
  gravarConfigReal,
  lerConfigReal,
  type ClienteRpc,
} from "@/lib/eva/fluxos/persistencia";
import type { Binding, TipoNo } from "@/lib/eva/fluxos/tipos-no";
import { validarNo } from "@/lib/eva/fluxos/validacao";
import { FLUXO_NODE_TYPES } from "@/lib/eva/fluxos/types";

registerFluxosAgentesTab(({ empresaId }) => (
  <AgentesUnificados empresaId={empresaId ?? undefined} />
));

function EditorW5({ node, flow, readOnly, onChange }: FluxoNodeEditorProps) {
  const tipo = node.type as TipoNo;
  const Editor = EDITORES_DE_NO[tipo];
  const empresaId = flow?.empresa_id ?? "";
  const config = node.config as Record<string, unknown>;
  const binding = flow?.kind === "SISTEMA" ? (config.binding as Binding | undefined) : undefined;
  const [dados, setDados] = useState<EditorDados>(DADOS_VAZIOS);
  const [msg, setMsg] = useState<{ ok: boolean; texto: string } | null>(null);
  const [gravando, setGravando] = useState(false);
  const rpc: ClienteRpc = { rpc: rawRpc };
  const erros = useMemo(() => validarNo(tipo, config), [tipo, config]);

  useEffect(() => {
    if (!empresaId) return;
    let vivo = true;
    carregarDadosEditor(supabase as never, empresaId)
      .then((d) => vivo && setDados(d))
      .catch(() => undefined);
    return () => {
      vivo = false;
    };
  }, [empresaId]);

  // Nos fluxos SISTEMA, mostra o valor que vale hoje na configuração real.
  useEffect(() => {
    if (!binding || !empresaId) return;
    let vivo = true;
    lerConfigReal(rpc, empresaId, binding)
      .then((real) => vivo && Object.keys(real).length && onChange({ config: real as never }))
      .catch(() => undefined);
    return () => {
      vivo = false;
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [node.id, empresaId]);

  const aplicarNaReal = async () => {
    if (!binding) return;
    if (Object.keys(erros).length) {
      setMsg({ ok: false, texto: Object.values(erros)[0] });
      return;
    }
    setGravando(true);
    setMsg(null);
    try {
      const resumo = await gravarConfigReal(rpc, empresaId, binding, config);
      setMsg({
        ok: true,
        texto: `Gravado na configuração real. ${resumo}. Salve o rascunho para registrar a versão.`,
      });
    } catch (e) {
      setMsg({ ok: false, texto: erroEmPortugues(e instanceof Error ? e.message : undefined) });
    } finally {
      setGravando(false);
    }
  };

  return (
    <div className="space-y-3">
      <div className="space-y-1.5">
        <Label htmlFor="fluxo-nome-passo">Nome do passo</Label>
        <Input
          id="fluxo-nome-passo"
          value={node.label}
          disabled={readOnly}
          onChange={(e) => onChange({ label: e.target.value })}
        />
      </div>
      <fieldset disabled={readOnly || gravando} className="min-w-0 border-0 p-0">
        <Editor
          config={config}
          onChange={(c) => onChange({ config: c as never })}
          erros={erros}
          dados={dados}
          binding={binding}
          empresaId={empresaId}
          rotuloDoPasso={node.label}
          onAgenteCriado={(a) => setDados((d) => ({ ...d, agentes: [...d.agentes, a] }))}
        />
      </fieldset>
      {binding && !readOnly ? (
        <Button type="button" size="sm" onClick={() => void aplicarNaReal()} disabled={gravando}>
          {gravando ? "Gravando…" : "Gravar na configuração real"}
        </Button>
      ) : null}
      {msg ? (
        <p
          role={msg.ok ? "status" : "alert"}
          className={`text-xs ${msg.ok ? "text-success" : "text-destructive"}`}
        >
          {msg.texto}
        </p>
      ) : null}
    </div>
  );
}

for (const tipo of FLUXO_NODE_TYPES) {
  if (tipo in EDITORES_DE_NO) registerFluxoNodeEditor(tipo, EditorW5 as never);
}
