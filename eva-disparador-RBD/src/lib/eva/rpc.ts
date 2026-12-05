import {
  rawRpc,
  type EvaRpcArgsParam,
  type EvaRpcName,
  type EvaRpcReturns,
} from "@/integrations/supabase/rpc";

/**
 * Chamador de RPC do Supabase para as telas: lança erro em vez de devolver `{ data, error }`.
 *
 * O nome da RPC é sempre conferido contra o catálogo gerado do banco. Sem tipo explícito
 * (`rpc("nome", args)`), parâmetros e retorno também vêm do catálogo. Com tipo explícito
 * (`rpc<Formato>("nome", args)`) a tela diz o formato que espera do retorno e os parâmetros
 * seguem soltos. O `failureCode` só aparece quando o banco responde erro sem texto
 * (ex.: `eva_academy_rpc_failed:nome_da_rpc`), para o log dizer qual chamada falhou.
 */
export function createRpcCaller(failureCode: string) {
  async function rpc<N extends EvaRpcName>(
    name: N,
    ...rest: EvaRpcArgsParam<N>
  ): Promise<EvaRpcReturns<N>>;
  async function rpc<T = unknown>(name: EvaRpcName, args?: Record<string, unknown>): Promise<T>;
  async function rpc(name: EvaRpcName, args: Record<string, unknown> = {}): Promise<unknown> {
    const { data, error } = await rawRpc(name, args);
    if (error) throw new Error(error.message || `${failureCode}:${name}`);
    return data;
  }
  return rpc;
}
