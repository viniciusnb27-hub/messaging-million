# Gestão de Imóveis: ativação da consulta de CNPJ

O cadastro PJ usa o `company-lookup` do Super Gestor, que valida o usuário, tenant,
permissões e limite de consultas. A chamada segue assinada para o gateway existente
`eva-public-data`; o EVA resolve o vínculo autorizado e consulta o Cofre Yatta pelo
mesmo pipeline de normalização, cache, proveniência e evidência usado pelas demais
consultas de dados públicos. A tela aceita CNPJ numérico e alfanumérico, normaliza
para maiúsculas e valida os dígitos verificadores pelo manual técnico da
[Receita Federal](https://www.gov.br/receitafederal/pt-br/centrais-de-conteudo/publicacoes/documentos-tecnicos/cnpj/manual-dv-cnpj.pdf/view).

## Configuração dos projetos

Antes de habilitar a consulta em ambiente compartilhado, configure os dois projetos
Supabase:

- No projeto Super Gestor, configure `EVA_CNPJ_LOOKUP_URL` com
  `https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/eva-public-data`.
- No projeto Super Gestor, configure `EVA_SUPABASE_ANON_KEY` com a chave `anon`
  JWT legada do projeto EVA. Ela é enviada nos cabeçalhos `apikey` e `Authorization:
Bearer` para passar pela verificação JWT da plataforma; a autorização S2S
  continua dependendo da assinatura HMAC e do vínculo de tenant validado pelo
  handler EVA. Chaves `publishable` opacas não substituem esse JWT.
- Em ambos os projetos, configure `YATTA_SG_CNPJ_LOOKUP_HMAC_SECRET` com o mesmo
  segredo aleatório de pelo menos 32 bytes. Gere e distribua o segredo por um canal
  seguro; não o inclua em código, migration, chat, ticket ou log.
- No projeto EVA, confirme que `COFRE_CRM_API_BASE_URL` e `COFRE_CRM_API_TOKEN`
  estão configurados no cofre/server config existente.
- Aplique as migrations dos dois repositórios e publique as Edge Functions pelo
  fluxo de CI aprovado para cada projeto.

## Perfil EVA Flow deste candidato

O `deploy/docker-compose.flow.yml` compila o navegador com `VITE_USE_MOCKS=false`,
sem iniciar `mock-api`, e exige `VITE_SUPABASE_URL` e `VITE_SUPABASE_ANON_KEY`.
Esses dois valores são configuração pública do cliente; não passe chave `service_role`
ao build. O catálogo EVA Flow mantém seis opções comerciais por parceiro: assistência
funerária, telemedicina, venda e locação de veículos, Gestão de Imóveis e contratos de
software. Esse catálogo indica disponibilidade da oferta;
`tenants/eva-flow.json.modules` indica somente a seleção ativa deste tenant e é a lista
enviada ao provisionamento como entitlements. Neste perfil, Gestão de Imóveis está
selecionada e as outras opções não estão habilitadas. Cada parceiro faz sua própria
seleção no respectivo arquivo de tenant; o resolvedor acrescenta apenas dependências
aos módulos selecionados. A navegação e as rotas verificam essa configuração, e o
banco/Edge Functions continuam sendo a autoridade final por tenant. Paglog, assinatura
e portal de pagamento continuam desativados até aprovação própria.

Essa configuração prepara o caminho real do navegador, mas não configura por si só
um projeto Supabase nem comprova uma implantação. O destino de produção do Super
Gestor e a compatibilidade do schema/autenticação ainda precisam ser confirmados
antes de aplicar migrations ou publicar funções.

## Vínculos de tenant

O EVA só atende os tenants vinculados a uma empresa EVA. Obtenha o
`organization_id` de cada tenant em `platform_tenants` e o `empresa_id` correspondente
em `crm_empresas`. Um C-Level autenticado no EVA deve executar a RPC abaixo para
cada tenant, substituindo os IDs e registrando um motivo operacional:

```sql
select public.admin_set_sg_company_lookup_link(
  p_tenant_slug := 'eva-flow',
  p_organization_id := '<organization UUID do Super Gestor>',
  p_empresa_id := '<empresa UUID do EVA>',
  p_enabled := true,
  p_reason := 'Habilitar consulta de CNPJ para Gestão de Imóveis'
);
```

Repita para `luto-cruzeiro`. A RPC exige a sessão C-Level do EVA; execute-a por
uma sessão autenticada que preserve `auth.uid()`, e não por um editor SQL sem o
contexto de usuário. O vínculo é auditado e pode ser desabilitado chamando a mesma
RPC com `p_enabled := false` e um motivo.

## Validação de ativação

Depois de configurar os vínculos, faça uma consulta autenticada de CNPJ de teste em
cada tenant e confirme que a resposta informa `YATTA_COFRE_CNPJ`, proveniência e
`evidence_id`. Confirme também que tenant sem vínculo, usuário sem as permissões
necessárias, CNPJ inválido e repetição de assinatura são recusados. A consulta não
é KYC e não altera o cadastro até o gestor salvar o imóvel e o devedor.

## Limite da validação deste candidato

O E2E de CNPJ usa uma sessão e respostas sintéticas, com as rotas de autenticação,
lookup e gravação interceptadas pelo Playwright. Ele verifica preenchimento,
tentativa novamente após erro, descarte de resposta antiga, cabeçalhos e payloads
de `eva-flow` e `luto-cruzeiro`. Não valida o JWT no Supabase, não chama EVA/Cofre e
não lê de volta uma linha persistida. A gravação é validada como payload de chamada,
não como persistência confirmada.

O teste de cada tenant é cobertura de integração simulada; a homologação ainda
depende de um destino Super Gestor com schema e fluxo de autenticação compatíveis,
dos IDs mapeados de organização e empresa EVA, dos segredos inseridos no cofre
seguro e da execução das migrations e funções EVA no projeto correspondente. Não
declare o serviço pronto para produção com base apenas nesses testes ou em CI verde.
