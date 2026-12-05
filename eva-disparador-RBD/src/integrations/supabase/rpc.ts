import { supabase } from "./client";
import type { EvaRpcCatalog } from "./rpc-types";

/**
 * Chamada tipada de RPC do Supabase, única para o frontend.
 *
 * O catálogo `EvaRpcCatalog` (./rpc-types.ts) vem dos tipos do banco de produção e cobre só as
 * RPCs que o `src` chama. O nome da RPC e os parâmetros são conferidos na compilação; o retorno
 * vem com o tipo do banco (`Json` quando a função devolve jsonb, e a tela estreita para o formato
 * que usa). O único cast fica aqui: o cliente gerado em ./types.ts ainda não conhece essas funções.
 *
 * Parâmetros aceitam `null` além do tipo gerado: o gerador marca só "tem padrão" (opcional) e não
 * sabe se o parâmetro aceita nulo, e o PostgREST aceita `null` normalmente.
 */
export type EvaRpcName = keyof EvaRpcCatalog;

type ArgsOf<E> = E extends { Args: infer A } ? A : never;
type ReturnsOf<E> = E extends { Returns: infer R } ? R : never;
type Nullable<A> = A extends Record<string, unknown> ? { [K in keyof A]: A[K] | null } : never;

export type EvaRpcArgs<N extends EvaRpcName> = Nullable<ArgsOf<EvaRpcCatalog[N]>>;
export type EvaRpcReturns<N extends EvaRpcName> = ReturnsOf<EvaRpcCatalog[N]>;

/** Parâmetros opcionais quando a função não recebe nenhum. */
export type EvaRpcArgsParam<N extends EvaRpcName> = [ArgsOf<EvaRpcCatalog[N]>] extends [never]
  ? [args?: Record<string, never>]
  : [args: EvaRpcArgs<N>];

export type EvaRpcError = { message?: string; code?: string; details?: string; hint?: string };
export type EvaRpcResult<T> = { data: T | null; error: EvaRpcError | null };

type RawRpc = (name: string, args?: Record<string, unknown>) => PromiseLike<EvaRpcResult<unknown>>;

/** Chamada crua de RPC pelo nome (uso interno dos chamadores tipados). */
export function rawRpc(name: string, args?: Record<string, unknown>) {
  const invoke = supabase.rpc.bind(supabase) as unknown as RawRpc;
  return invoke(name, args);
}

/**
 * RPC tipada com o mesmo formato `{ data, error }` do supabase-js: o erro NÃO é lançado, quem
 * chama trata como antes.
 */
export async function evaRpc<N extends EvaRpcName>(
  name: N,
  ...[args]: EvaRpcArgsParam<N>
): Promise<EvaRpcResult<EvaRpcReturns<N>>> {
  const { data, error } = await rawRpc(name, args as Record<string, unknown> | undefined);
  return { data: data as EvaRpcReturns<N> | null, error };
}
