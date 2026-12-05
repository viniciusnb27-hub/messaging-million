/**
 * O editor guarda o nó "vendedor" com `criterios` em objeto e `sla_acao`; o motor SQL (validador e
 * avaliador) usa `criterios` em lista e `sla_destino`. Estas funções traduzem nos dois sentidos:
 * ao abrir o desenho (motor para editor) e ao salvar (editor para motor). Idempotentes.
 */
type Cfg = Record<string, unknown>;
type CriterioMotor = { tipo: string; valor?: number };

const isObj = (v: unknown): v is Cfg => typeof v === "object" && v !== null && !Array.isArray(v);
const numero = (v: unknown): number | null => {
  if (v === null || v === undefined || v === "") return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
};

/** chave do editor (ou do padrão do catálogo) para o tipo do motor. `bool` = sem valor. */
const DO_EDITOR: Array<{ chaves: string[]; tipo: string; bool: boolean }> = [
  { chaves: ["b2b_5_mais"], tipo: "b2b_vidas", bool: true },
  { chaves: ["vidas_minimas"], tipo: "b2b_vidas", bool: false },
  { chaves: ["pediu_humano"], tipo: "pediu_humano", bool: true },
  { chaves: ["reclamacao"], tipo: "reclamacao", bool: true },
  { chaves: ["revenda_franquia", "lead_de_revenda"], tipo: "revenda", bool: true },
  { chaves: ["objecao_voltas", "objecoes_maximas"], tipo: "objecao_voltas", bool: false },
  { chaves: ["link_nao_pago_horas"], tipo: "link_nao_pago_horas", bool: false },
  { chaves: ["voltou_vezes"], tipo: "voltou_sem_fechar", bool: false },
  { chaves: ["anual_familia_vidas"], tipo: "plano_anual_familia", bool: false },
  { chaves: ["valor_minimo_cents"], tipo: "valor_alto", bool: false },
  { chaves: ["proposta_parada_horas"], tipo: "proposta_parada_horas", bool: false },
];

/** Objeto do editor para a lista do motor. Lista que já vem do motor passa sem mudar. */
export function criteriosParaMotor(criterios: unknown): CriterioMotor[] {
  if (Array.isArray(criterios)) return criterios as CriterioMotor[];
  if (!isObj(criterios)) return [];
  const lista: CriterioMotor[] = [];
  const vistos = new Set<string>();
  for (const m of DO_EDITOR) {
    for (const chave of m.chaves) {
      const v = criterios[chave];
      if (v === undefined || v === null || v === false || v === "") continue;
      if (vistos.has(m.tipo)) continue;
      if (m.bool) {
        if (v === true) {
          lista.push({ tipo: m.tipo });
          vistos.add(m.tipo);
        }
      } else {
        const n = numero(v);
        if (n !== null) {
          lista.push({ tipo: m.tipo, valor: n });
          vistos.add(m.tipo);
        }
      }
    }
  }
  return lista;
}

/** Lista do motor para o objeto do editor. Objeto que já vem do editor passa sem mudar. */
export function criteriosParaEditor(criterios: unknown): Cfg {
  if (!Array.isArray(criterios)) return isObj(criterios) ? criterios : {};
  const obj: Cfg = {};
  for (const item of criterios) {
    if (!isObj(item) || item.ativo === false) continue;
    const valor = numero(item.valor);
    switch (item.tipo) {
      case "b2b_vidas":
        obj.b2b_5_mais = true;
        break;
      case "pediu_humano":
        obj.pediu_humano = true;
        break;
      case "reclamacao":
        obj.reclamacao = true;
        break;
      case "revenda":
        obj.revenda_franquia = true;
        break;
      case "objecao_voltas":
        if (valor !== null) obj.objecao_voltas = valor;
        break;
      case "link_nao_pago_horas":
        if (valor !== null) obj.link_nao_pago_horas = valor;
        break;
      case "voltou_sem_fechar":
        if (valor !== null) obj.voltou_vezes = valor;
        break;
      case "plano_anual_familia":
        if (valor !== null) obj.anual_familia_vidas = valor;
        break;
      case "valor_alto":
        if (valor !== null) obj.valor_minimo_cents = valor;
        break;
      case "proposta_parada_horas":
        if (valor !== null) obj.proposta_parada_horas = valor;
        break;
      default:
        break;
    }
  }
  return obj;
}

export function vendedorParaMotor(config: Cfg): Cfg {
  const { sla_acao, ao_estourar_sla, criterios, ...resto } = config;
  const acao = String(sla_acao ?? ao_estourar_sla ?? "");
  const destino =
    acao === "diretoria" || acao === "sobe_para_diretoria"
      ? "diretoria"
      : acao === "volta_eva" || acao === "volta_para_eva"
        ? "eva"
        : undefined;
  return {
    ...resto,
    ...(criterios !== undefined ? { criterios: criteriosParaMotor(criterios) } : {}),
    ...(destino && resto.sla_destino === undefined ? { sla_destino: destino } : {}),
  };
}

export function vendedorParaEditor(config: Cfg): Cfg {
  const { sla_destino, criterios, ...resto } = config;
  const acao =
    sla_destino === "diretoria" ? "diretoria" : sla_destino === "eva" ? "volta_eva" : undefined;
  return {
    ...resto,
    ...(criterios !== undefined ? { criterios: criteriosParaEditor(criterios) } : {}),
    ...(acao && resto.sla_acao === undefined ? { sla_acao: acao } : {}),
  };
}

/** Desenho do editor para o formato que o banco valida e executa. */
export function graphParaMotor<T extends { nodes: Array<{ type: string; config: unknown }> }>(
  graph: T,
): T {
  return {
    ...graph,
    nodes: graph.nodes.map((n) =>
      n.type === "vendedor" ? { ...n, config: vendedorParaMotor(n.config as Cfg) } : n,
    ),
  };
}
