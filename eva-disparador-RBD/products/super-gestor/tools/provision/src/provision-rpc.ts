/**
 * RPC público da provisão (supabase/migrations/202610190010; no banco da EVA,
 * gestor.command_provision_tenant). A função que grava fica no schema interno
 * (app no projeto antigo, gestor_private na EVA), que a API do Supabase não
 * mostra; chamar o nome dela pelo RPC falhava para todos os tenants.
 * Só o service_role executa.
 */
export const PROVISION_RPC = "command_provision_tenant";

/** E-mail ainda não definido pelo cliente: o convite não é gravado. */
export function isPlaceholderAdminEmail(email: string): boolean {
  return /A_DEFINIR|example\.com/i.test(email);
}

/**
 * E-mail de teste em domínio reservado (RFC 2606: .invalid, .test, .example).
 * O convite é gravado no banco, mas o Auth não envia e-mail nem cria usuário:
 * o administrador fica como convite pendente.
 */
export function isTestAdminEmail(email: string): boolean {
  return /\.(invalid|test|example)$/i.test(email.trim());
}
