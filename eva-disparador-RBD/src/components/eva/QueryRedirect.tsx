import { Navigate, useLocation } from "react-router-dom";

/**
 * Redirect que leva junto os parâmetros de busca da URL antiga (`keep`) e acrescenta fixos (`set`).
 * Usado nas telas fundidas: /logs → /inbox?aba=historico, /agents?agente=x → /fluxos?aba=agentes&agente=x.
 */
export function QueryRedirect({
  to,
  set,
  keep = [],
}: {
  to: string;
  set?: Record<string, string>;
  keep?: readonly string[];
}) {
  const { search } = useLocation();
  const entrada = new URLSearchParams(search);
  const saida = new URLSearchParams(set);
  for (const chave of keep) {
    const valor = entrada.get(chave);
    if (valor && !saida.has(chave)) saida.set(chave, valor);
  }
  const query = saida.toString();
  return <Navigate to={query ? `${to}?${query}` : to} replace />;
}
