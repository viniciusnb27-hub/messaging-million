/**
 * A empresa operadora da plataforma se chama MobiMedical no banco, mas MobiMedical é um produto.
 * Na tela ela aparece como EVA. Só muda a exibição: o nome em crm_empresas e a identidade
 * jurídica continuam os mesmos (decisão do dono de 07/11/2026).
 */
export const EMPRESA_OPERADORA_ID = "8669ed16-61bf-41e1-a95a-35d27ea2972e";
export const EMPRESA_OPERADORA_ROTULO = "EVA";

export function rotuloEmpresa(empresaId: string | null | undefined, nome: string | undefined) {
  return empresaId === EMPRESA_OPERADORA_ID ? EMPRESA_OPERADORA_ROTULO : nome;
}
