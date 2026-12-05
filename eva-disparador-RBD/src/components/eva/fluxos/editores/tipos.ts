import type { ReactElement } from "react";
import type { Binding, TipoNo } from "@/lib/eva/fluxos/tipos-no";

export type OpcaoAgente = {
  id: string;
  name: string;
  type: string;
  status: string;
  prompt_compiled: string | null;
};
export type OpcaoEtapa = {
  funnel_key: string;
  name: string;
  funnel_block: string | null;
  funnel_mode: string | null;
  position: number;
};
export type OpcaoSimples = { id: string; nome: string };
export type OpcaoModelo = { chave: string; nome: string; texto: string };

/** Dados reais que os editores oferecem para escolha. A W2 pode injetar os seus. */
export type EditorDados = {
  agentes: OpcaoAgente[];
  etapas: OpcaoEtapa[];
  vendedores: OpcaoSimples[];
  filas: OpcaoSimples[];
  produtos: OpcaoSimples[];
  chips: OpcaoSimples[];
  campanhas: OpcaoSimples[];
  modelos: OpcaoModelo[];
};

export const DADOS_VAZIOS: EditorDados = {
  agentes: [],
  etapas: [],
  vendedores: [],
  filas: [],
  produtos: [],
  chips: [],
  campanhas: [],
  modelos: [],
};

export type Config = Record<string, unknown>;

export type EditorProps = {
  config: Config;
  onChange: (config: Config) => void;
  erros: Record<string, string>;
  dados: EditorDados;
  binding?: Binding;
  /** Empresa do fluxo e nome do passo: o editor de agente usa para criar o agente do passo. */
  empresaId?: string;
  rotuloDoPasso?: string;
  onAgenteCriado?: (agente: OpcaoAgente) => void;
};

export type EditorDoTipo = (props: EditorProps) => ReactElement;
export type RegistroEditores = Record<TipoNo, EditorDoTipo>;
