import { variaveisDesconhecidas } from "./mensagem";
import {
  CRITERIOS_VENDEDOR_BOOLEANOS,
  CRITERIOS_VENDEDOR_NUMERICOS,
  EVENTO_COM_NUMERO,
  type Binding,
  type TipoNo,
} from "./tipos-no";

export type Erros = Record<string, string>;
type Cfg = Record<string, unknown>;

const num = (v: unknown): number | null => {
  if (v === "" || v === null || v === undefined) return null;
  const n = Number(v);
  return Number.isFinite(n) ? n : null;
};
const txt = (v: unknown) => (typeof v === "string" ? v.trim() : "");

/** Valida o config de um nó. Devolve { campo: mensagem em PT-BR }; vazio = pode salvar. */
export function validarNo(tipo: TipoNo, config: Cfg): Erros {
  const e: Erros = {};
  const binding = config.binding as Binding | undefined;
  switch (tipo) {
    case "gatilho": {
      if (!txt(config.event)) e.event = "Escolha o que dispara este fluxo.";
      const extra = EVENTO_COM_NUMERO[txt(config.event)];
      if (extra) {
        const n = num((config.params as Cfg | undefined)?.[extra.campo]);
        if (n === null || n < 1) e.params = `Informe ${extra.rotulo.toLowerCase()} (mínimo 1).`;
      }
      break;
    }
    case "agente":
      if (txt(config.modo) === "eva") {
        if (!["venda", "suporte", "pos_venda"].includes(txt(config.papel)))
          e.papel = "Escolha o papel que a Eva usa (venda, suporte ou pós-venda).";
      } else if (!txt(config.agent_id)) e.agent_id = "Escolha um agente.";
      if (txt(config.objetivo).length > 500)
        e.objetivo = "O objetivo pode ter no máximo 500 caracteres.";
      break;
    case "mensagem": {
      const texto = txt(config.texto);
      const usaTemplate = Boolean(txt(config.template_key));
      if (!usaTemplate && !texto) e.texto = "Escreva a mensagem ou escolha um modelo.";
      const minimo = binding ? 10 : 3;
      if (texto && texto.length < minimo)
        e.texto = `A mensagem precisa ter pelo menos ${minimo} caracteres.`;
      if (texto.length > 1000) e.texto = "A mensagem pode ter no máximo 1000 caracteres.";
      const desconhecidas = variaveisDesconhecidas(texto);
      if (desconhecidas.length)
        e.texto = `Variável desconhecida: {${desconhecidas[0]}}. Use as variáveis da lista.`;
      if (config.voz === true && config.canal === "email") e.voz = "Voz só funciona no WhatsApp.";
      if (config.voz === true && texto.length > 600)
        e.voz = "Para virar voz, a mensagem deve ter até 600 caracteres.";
      break;
    }
    case "espera": {
      const horas = num(config.horas);
      const dias = num(config.dias);
      if (horas === null && dias === null) e.horas = "Informe quanto tempo esperar.";
      else {
        const valor = (horas ?? dias) as number;
        if (valor < 1) e.horas = "A espera mínima é de 1 hora (ou 1 dia).";
        if (horas !== null && horas > 24 * 30) e.horas = "A espera máxima é de 30 dias.";
        if (dias !== null && dias > 60) e.dias = "A espera máxima é de 60 dias.";
        if (binding?.kind === "followup_passo" && horas !== null && horas > 168)
          e.horas = "No follow-up, a espera máxima é de 7 dias (168 horas).";
        if (binding?.kind === "regua_dias") {
          const alvo = dias ?? 0;
          if (binding.campo === "suspend_after_days" && (alvo < 1 || alvo > 60))
            e.dias = "A suspensão acontece entre 1 e 60 dias após o vencimento.";
          if (binding.campo === "warn_days_before" && (alvo < 0 || alvo > 10))
            e.dias = "O aviso vai de 0 a 10 dias antes.";
        }
      }
      break;
    }
    case "condicao":
      if (!txt(config.campo)) e.campo = "Escolha o campo a conferir.";
      if (!txt(config.operador)) e.operador = "Escolha como comparar.";
      if (
        !["respondeu", "pagou", "consultou"].includes(txt(config.campo)) &&
        txt(config.valor) === ""
      )
        e.valor = "Informe o valor da comparação.";
      if (
        txt(config.campo) === "vidas" &&
        (num(config.valor) === null || (num(config.valor) as number) < 1)
      )
        e.valor = "Vidas deve ser um número a partir de 1.";
      break;
    case "intencao": {
      const h = num(config.aguardar_horas);
      if (h !== null && (h < 1 || h > 168))
        e.aguardar_horas = "A espera pela resposta vai de 1 a 168 horas.";
      break;
    }
    case "etapa_crm":
      if (!txt(config.funnel_key)) e.funnel_key = "Escolha a etapa do funil.";
      break;
    case "financeiro":
      if (!txt(config.acao)) e.acao = "Escolha a ação financeira.";
      break;
    case "humano":
      if (!txt(config.fila) && !txt(config.vendedor)) e.fila = "Escolha uma fila ou um vendedor.";
      break;
    case "vendedor": {
      const c = (config.criterios ?? {}) as Cfg;
      const algum =
        CRITERIOS_VENDEDOR_BOOLEANOS.some((k) => c[k.chave] === true) ||
        CRITERIOS_VENDEDOR_NUMERICOS.some((k) => num(c[k.chave]) !== null);
      if (!algum) e.criterios = "Marque pelo menos um critério de entrada.";
      for (const k of CRITERIOS_VENDEDOR_NUMERICOS) {
        const n = num(c[k.chave]);
        if (
          c[k.chave] !== undefined &&
          c[k.chave] !== null &&
          (n === null || n < k.min || n > k.max)
        )
          e[k.chave] = `${k.rotulo}: de ${k.min} a ${k.max}.`;
      }
      // Com a distribuição da EVA (eva_franquia_distribuir_lead) a escolha do vendedor é automática.
      if (!txt(config.fila) && !txt(config.vendedor) && !txt(config.distribuicao))
        e.fila = "Escolha um vendedor ou uma fila.";
      const sla = num(config.sla_horas);
      if (sla === null || sla < 1 || sla > 168)
        e.sla_horas = "O prazo do vendedor vai de 1 a 168 horas.";
      if (!["volta_eva", "diretoria"].includes(txt(config.sla_acao)))
        e.sla_acao = "Escolha o que acontece se o prazo estourar.";
      break;
    }
    case "fim":
      if (!txt(config.resultado)) e.resultado = "Escolha o resultado final.";
      break;
  }
  return e;
}
