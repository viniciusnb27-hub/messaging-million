// Decisão do dono de 26/10 (item 8): a Diretoria administra e não vende. As telas da carteira
// pessoal de quem vende saem do menu e do hub da Diretoria (c_level, ou admin que é a
// Diretoria) e, abertas pela URL direta, levam à visão gerencial equivalente em vez de uma
// tela vazia. Para vendedor, supervisor e franqueado nada muda.

/** Tela pessoal de quem vende -> visão gerencial equivalente da Diretoria. */
export const DIRETORIA_TELAS_PESSOAIS: Readonly<Record<string, string>> = {
  // Meu Dia -> Visão geral (o Cockpit foi unificado nela).
  "/crm/meu-dia": "/dashboard",
  // Minhas vendas (propostas, meta e comissão de quem vende) -> metas e vendas da equipe.
  "/crm/vendas": "/empresa",
  // Vender (a venda da própria unidade) -> franquias.
  "/franquia/vender": "/gestao/franquias",
};

type DiretoriaContext = {
  roles?: readonly string[] | null;
  ownerCLevel?: boolean | null;
} | null;

export function isDiretoria(context: DiretoriaContext | undefined) {
  return Boolean(context && (context.ownerCLevel === true || context.roles?.includes("c_level")));
}

export function isTelaPessoalDeVendedor(path: string) {
  return Object.prototype.hasOwnProperty.call(DIRETORIA_TELAS_PESSOAIS, path);
}

/** Para onde a Diretoria vai ao abrir uma tela pessoal; null quando não se aplica. */
export function diretoriaRedirectPessoal(path: string, context: DiretoriaContext | undefined) {
  return isDiretoria(context) && isTelaPessoalDeVendedor(path)
    ? DIRETORIA_TELAS_PESSOAIS[path]
    : null;
}
