# MobiMedical — reconciliação de fontes para pré-produção

Escopo: leitura de fontes indicadas pelo usuário e preparo local. Sem publicação no Notion, deploy, migração remota, cobrança ou envio. As datas nos nomes dos artefatos seguem UTC; esta rodada atravessa 04/09 no horário de São Paulo.

## Resultado das consultas

- EVA, consulta somente leitura: produto `MOBIMEDICAL` ativo; nenhuma oferta com `product_key` contendo `mobi`; nenhuma linha em `public.eva_academy_courses`. Isto não demonstra ausência de fontes legadas ou documentos externos.
- EVA: duas configurações Asaas em homologação, efeitos externos desligados. Configuração existente deve ser reaproveitada, mas não prova conta, segredo de webhook ou disponibilidade financeira end-to-end.
- Notion: buscas separadas por LSX e Academy sem resultados no workspace acessível. MobiMedical, plano, treinamento e API retornam playbooks e automações comerciais. Ausência em pesquisa não prova inexistência em outras páginas/conexões.
- Firefox: endereço histórico `/painel/api/` redirecionou para login nesta sessão. Não foram utilizadas credenciais nem efetuados testes no fornecedor.

## Fontes Notion efetivamente lidas

### Manual Mestre — Sistema Comercial Omnichannel MobiMedical

Status **Em revisão**, versão v1.1 de 30/07/2026. Determina fontes separadas de CRM, plataforma assistencial e financeiro; dados clínicos não devem entrar no CRM comercial ou Notion. Alterações de integração, preço e política exigem responsável, versão, teste e vigência. Não é contrato técnico da sala LSX.

Fonte: <mention-page url="https://app.notion.com/p/3ad9ae5a927c81c18718f58043d52386">Manual Mestre</mention-page>.

### Oferta, ICP e Proposta de Valor

Status **Em revisão**, versão v1.1 de 30/07/2026. Requer conferir cobertura, preço e vigência antes de vender; não contém a tabela operacional de quotas, dependentes ou validade. Não usar o checklist como se fosse uma configuração aprovada de plano.

Fonte: <mention-page url="https://app.notion.com/p/3ad9ae5a927c81eab175fde446412c41">Oferta, ICP e Proposta de Valor</mention-page>.

### Roteamento B2C → cadastro e acesso

Status **Mapeada**, documentação vazia e sem datas de testes registradas. Define identidade validada, consentimento, prevenção de duplicidade, recuperação e acesso temporário seguro. Não fornece endpoints/payloads de sessão ou prova de implementação.

Fonte: <mention-page url="https://app.notion.com/p/3ad9ae5a927c811ea04aee3189c970bc">Roteamento B2C</mention-page>.

### Onboarding B2C e Ativação do Primeiro Acesso

Status **Em revisão**, versão v1.1 de 30/07/2026. Entrada após pagamento ou condição comercial confirmada e cadastro autorizado; confirmar plano/titular/dependentes, acesso efetivo e registrar vida ativa somente após critério definido. Não especifica qual evento financeiro autoriza cada cobertura nem os limites de dependentes.

Fonte: <mention-page url="https://app.notion.com/p/3ad9ae5a927c8163908bc44aae8e89bc">Onboarding B2C</mention-page>.

## Decisões para implementação

1. Reaproveitar as autoridades existentes de identidade, CRM, financeiro e Academy; não criar tabelas paralelas como substituição tácita.
2. Manter regras ausentes explicitamente indisponíveis; não preencher preços, quotas, rubrica ou políticas com fixtures.
3. Academy: preservar limiar e método histórico documentado; aluno não pode declarar nota autoritativa. Não inventar avaliação manual do supervisor, pois o contrato do Éden exige cálculo no servidor.
4. LSX: recuperar documentação autenticada de `patient_link`/`magic_link`, domínio, sessão e retorno antes de implementar proxy/iframe. Requisito de domínio MobiMedical não é prova de suporte técnico do fornecedor.
5. Configuração de webhook deve vincular segredo verificado, configuração financeira, conta e empresa exclusivamente no servidor. API key de chamadas outbound não é token webhook.

## Gate local corrigido

O analisador `scripts/yatta-lab/eva-changed.mjs` retornava zero arquivos quando base e HEAD coincidiam, ignorando o trabalho local. Agora reúne alterações commitadas, tracked locais e untracked não ignoradas; não aceita resultado parcial em erro e mantém ambos os caminhos de renames. Seis testes em repositórios Git descartáveis passaram. A análise real passou a exigir certificação completa, incluindo caminhos UNKNOWN; isto não equivale a certificação aprovada.

## Fontes

- <mention-page url="https://app.notion.com/p/3ad9ae5a927c81c18718f58043d52386">Manual Mestre</mention-page>
- <mention-page url="https://app.notion.com/p/3ad9ae5a927c81eab175fde446412c41">Oferta, ICP e Proposta de Valor</mention-page>
- <mention-page url="https://app.notion.com/p/3ad9ae5a927c811ea04aee3189c970bc">Roteamento B2C</mention-page>
- <mention-page url="https://app.notion.com/p/3ad9ae5a927c8163908bc44aae8e89bc">Onboarding B2C</mention-page>
- `docs/operations/mobimedical-finance-wiring-contract-20260904.md`
- `docs/operations/lsx-source-crosscheck-20260905.md`
