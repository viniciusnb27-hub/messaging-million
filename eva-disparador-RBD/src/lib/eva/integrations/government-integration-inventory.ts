export type GovernmentIntegrationState =
  | "implemented_no_live_proof"
  | "prepared_not_authorized"
  | "not_integrated"
  | "not_planned";

export type GovernmentIntegrationInventoryItem = {
  id: string;
  name: string;
  purpose: string;
  authority: string;
  state: GovernmentIntegrationState;
  stateLabel: string;
  contractOrganized: boolean;
  persisted: boolean;
  runtimeProven: boolean;
  integrated: boolean;
  organizationEvidence: string;
  integrationEvidence: string;
  nextGate: string;
  detailsPath?: string;
};

/**
 * Build-time inventory, not runtime health.
 *
 * An item may only set `integrated: true` after the protected runtime read model
 * supplies a real receipt plus evidence of normalized persistence/consumption.
 */
export const governmentIntegrationInventory = [
  {
    id: "rfb-incremental",
    name: "Receita Federal — carga incremental",
    purpose: "Atualizar a base CNPJ por release, sem reconstrução integral.",
    authority: "Dados Abertos CNPJ / YATTA_COFRE_CNPJ",
    state: "prepared_not_authorized",
    stateLabel: "Preparada, não autorizada",
    contractOrganized: true,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Contrato, manifesto, checksum, diff, upsert e runner local preparados.",
    integrationEvidence: "Sem writer do Cofre, scheduler, execução remota ou recibo de ingestão.",
    nextGate: "Vincular o schema real do Cofre e autorizar apply + agendamento.",
  },
  {
    id: "cnpj-cofre",
    name: "CNPJ — consulta pontual",
    purpose: "Consultar fatos cadastrais de empresa sob autoridade única.",
    authority: "YATTA_COFRE_CNPJ (primária)",
    state: "implemented_no_live_proof",
    stateLabel: "Implementada, sem prova live",
    contractOrganized: true,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence:
      "Capability, policy, grant por empresa, gateway e proveniência modelados.",
    integrationEvidence:
      "Sem recibo live atual nem prova de consumo normalizado no CRM/Lead Vault.",
    nextGate: "Smoke autenticado por tenant e recibo de persistência/consumo.",
    detailsPath: "/integracoes/dados-publicos",
  },
  {
    id: "brasilapi-reference",
    name: "BrasilAPI — CEP e referências",
    purpose: "CEP, feriados, bancos, PIX, DDD, taxas e câmbio como referência pública.",
    authority: "BrasilAPI; CNPJ somente secondary-only",
    state: "implemented_no_live_proof",
    stateLabel: "Implementada, sem prova live",
    contractOrganized: true,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence:
      "Oito capabilities, normalização, retry, circuit breaker e cache modelados.",
    integrationEvidence: "Nenhum health/receipt live foi verificado nesta versão.",
    nextGate: "Read model factual por capability com freshness e último recibo.",
    detailsPath: "/integracoes/dados-publicos",
  },
  {
    id: "ibge-territorial",
    name: "IBGE — municípios e UFs",
    purpose: "Normalização territorial e segmentação geográfica.",
    authority: "IBGE",
    state: "not_integrated",
    stateLabel: "Não integrada",
    contractOrganized: false,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Sem capability, provider ou tabela específica na EVA.",
    integrationEvidence: "Sem ingestão, consulta ou recibo.",
    nextGate: "Definir capability, campos canônicos, atualização e tenant boundary.",
  },
  {
    id: "transparencia",
    name: "Portal da Transparência",
    purpose: "Enriquecimento de risco e relacionamento com o poder público.",
    authority: "CGU / Portal da Transparência",
    state: "not_integrated",
    stateLabel: "Não integrada",
    contractOrganized: false,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Sem contrato de dados ou adapter no repositório.",
    integrationEvidence: "Sem consulta, persistência ou recibo.",
    nextGate: "Validar finalidade, chave de acesso, limites e modelo de evidência.",
  },
  {
    id: "dados-gov",
    name: "Portal Brasileiro de Dados Abertos",
    purpose: "Descoberta governada de datasets úteis para produtos e inteligência.",
    authority: "dados.gov.br",
    state: "not_integrated",
    stateLabel: "Não integrada",
    contractOrganized: false,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Não há catálogo funcional ligado à EVA.",
    integrationEvidence: "Sem coleta, curadoria ou recibo de atualização.",
    nextGate: "Selecionar datasets por caso de uso; não integrar o portal inteiro.",
  },
  {
    id: "siorg-servicos",
    name: "SIORG e Serviços Públicos",
    purpose: "Referência de órgãos, estruturas e serviços governamentais.",
    authority: "SIORG / Portal de Serviços",
    state: "not_integrated",
    stateLabel: "Não integrada",
    contractOrganized: false,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Sem adapter, capability ou persistência específica.",
    integrationEvidence: "Sem consulta ou uso comprovado pela EVA.",
    nextGate: "Priorizar somente se houver workflow comercial ou operacional concreto.",
  },
  {
    id: "criminal-background",
    name: "Antecedentes criminais — PF",
    purpose: "Etapa posterior do funil de segurança EVA/Freemobi, sempre com revisão humana.",
    authority: "Polícia Federal / Conecta GOV.BR",
    state: "prepared_not_authorized",
    stateLabel: "Preparada, não autorizada",
    contractOrganized: true,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Contrato redigido, estados seguros e minimização de PII definidos.",
    integrationEvidence: "Sem elegibilidade Conecta, credencial, Edge Function ou consulta real.",
    nextGate: "Confirmar acesso, base legal, retenção e cofre de identidade antes do piloto.",
  },
  {
    id: "agro",
    name: "Agro — CAF, SICAR, SNCR e SIGEF",
    purpose: "Vertical futura para o Ricardo vender produtos no agro.",
    authority: "Órgãos responsáveis por cada cadastro",
    state: "not_planned",
    stateLabel: "Fora do escopo atual",
    contractOrganized: false,
    persisted: false,
    runtimeProven: false,
    integrated: false,
    organizationEvidence: "Mapeada apenas como oportunidade de produto.",
    integrationEvidence: "Nenhuma fonte agro está integrada à EVA.",
    nextGate: "Validar ICP e oferta; começar por Receita+CNAE+IBGE antes de cadastros restritos.",
  },
] as const satisfies readonly GovernmentIntegrationInventoryItem[];

export function assertGovernmentIntegrationInventory(
  items: readonly GovernmentIntegrationInventoryItem[],
) {
  const ids = new Set<string>();
  for (const item of items) {
    if (ids.has(item.id)) throw new Error(`Duplicate government integration id: ${item.id}`);
    ids.add(item.id);
    if (item.integrated || item.runtimeProven) {
      throw new Error(
        `${item.id} cannot be marked integrated by the build-time inventory; runtime proof is required`,
      );
    }
  }
}

assertGovernmentIntegrationInventory(governmentIntegrationInventory);
