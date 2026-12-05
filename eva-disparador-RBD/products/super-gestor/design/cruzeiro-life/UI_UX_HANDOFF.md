# Cruzeiro Life — direção UI/UX aprovada

Data: 22/09/2026. Estado: direção visual aprovada pelo usuário e revisão Sol concluída; pronta para implementação com Terra/Luna. Ainda não implementada nem publicada.

## Objetivo

Primeiro sistema de gestão da equipe: aprender a cadastrar, localizar, atualizar e acompanhar clientes com poucos passos. Preservar capacidades existentes sem expor todas no primeiro nível. Cadastro manual; dados fictícios até certificação operacional. Financeiro com frontend completo e ações externas bloqueadas até integração. A proposta visual não certifica backend, consentimento, segurança ou integração clínica.

## Referência e linguagem visual

Mock revisado: `/Users/edersonromualdodacostajunior/.codex/generated_images/01a0c046-115c-7923-8b7f-ba925a383fd5/exec-520c2b14-2a52-4886-84c3-c9eb78f2cf64.png`.

Usar o mock como referência de hierarquia, não copiar texto ou contagens como regras de negócio. Evoluir os componentes EVA/Yatta existentes: navy #101A2E, índigo #3156D3, fundo #F4F6FA, superfícies brancas, bordas discretas, sem gradientes, fotografias decorativas ou sombra pesada. Corpo 16px, metadados no mínimo 14px, título 28–32px. Escala de espaçamento 4/8/12/16/24/32, raio 6–8px. Ícones da biblioteca existente; nenhuma identidade gráfica nova improvisada.

## Navegação por tarefa e perfil

- Operação: Início, Clientes, Equipe comercial, Contratos, Telemedicina, Assistência.
- Gestão: Produtos, Financeiro, Configurações; subseções recolhidas. Vendas dentro da gestão comercial, sem misturar cadastro histórico com nova venda.
- Workflows, documentos e notificações continuam disponíveis como subseções contextuais de Gestão, sem sumir do produto. Importações ficam preservadas, fora do percurso inicial.
- Administração Yatta em área própria e apenas com permissão de plataforma. Configurações do cliente não são administração Yatta.
- Vendedor vê sua carteira e perfil; supervisor vê sua equipe; administração do tenant gerencia equipe e operação. Ocultar menu não substitui autorização no servidor.
- Cabeçalho único: título, contexto curto e uma ação principal. Busca contextual nas listas; sem busca global duplicada nesta versão.

## Telas e comportamento

| Tela               | Conteúdo principal e ação                                                                                   | Estados obrigatórios                                                                                                        |
| ------------------ | ----------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------- |
| Início             | Três indicadores compactos, pendências priorizadas e últimos cadastros; Cadastrar cliente                   | Base vazia convida ao primeiro cadastro; zero pendências significa operação em dia; erro não vira zero                      |
| Clientes           | Busca por nome/CPF/telefone, filtros por origem/responsável/status, lista paginada; Cadastrar cliente       | Sem clientes, sem resultados, carregamento, erro com tentar novamente                                                       |
| Cadastro           | Nome, CPF, telefone, vendedor e origem; seções opcionais para endereço/dependentes; Salvar cadastro         | Erros junto ao campo, manter dados em falha, evitar duplo envio, alerta ao sair com alterações                              |
| Detalhe do cliente | Nome/titular, origem, responsável; abas Resumo, Pessoas, Benefícios, Documentos, Histórico; Editar cadastro | Após salvar abrir o ID retornado; estado não encontrado explícito; nunca usar família fictícia como fallback                |
| Equipe comercial   | Busca, filtros de equipe/supervisor/acesso e lista; Novo vendedor                                           | Sem equipe, conta pendente de primeira senha, ativa, suspensa; evitar KPIs quebrados em linhas isoladas                     |
| Vendedor           | Dados, equipe, supervisor, carteira e acesso; edição e transferência auditada de carteira                   | Suspender não apaga carteira/histórico; senha temporária nunca reaparece em listagem ou log                                 |
| Contratos          | Busca, filtros, detalhe, versões, aprovação interna e PDF; Criar rascunho                                   | Rascunho, Em revisão, Aprovado internamente; aprovação interna não é assinatura jurídica                                    |
| Telemedicina       | Elegibilidade, requisitos de consentimento, solicitação EVA, resultado e acesso                             | Aguardando dados, Aguardando consentimento, Processando, Disponível, Falha, Em conferência; link somente após recibo válido |
| Assistência        | Solicitação, responsável, andamento e histórico                                                             | Aberto, Em atendimento, Concluído; ações contextuais e confirmação de conclusão                                             |
| Produtos           | Planos/benefícios, versões e configuração                                                                   | Rascunho e publicado internamente; não prometer cobertura ou preço não aprovados                                            |
| Financeiro         | Visão, cobranças, recebíveis e comissões como subseções; filtros e detalhes completos em homologação        | Integração Paglog pendente; simulação explícita, vazio, carregamento, erro; nunca fabricar quitação/Pix/boleto real         |
| Portal e acesso    | Login, primeiro acesso, recuperação, dados próprios, documentos e acesso MobiMedical                        | Token inválido/expirado, permissão negada, sessão expirada e link indisponível com orientação clara                         |

## Regras de produto que o design deve preservar

- Campo Origem exige escolha explícita: Cliente preexistente ou Nova aquisição. Na inclusão do acervo, preexistente aparece primeiro, mas não inferir a origem silenciosamente.
- Responsável comercial é atribuição operacional; não altera origem, não cria participação da parceria nem comissão. Alteração de origem exige administrador, motivo e histórico.
- Não obrigar e-mail/nascimento/endereço no cadastro essencial. Requisitos adicionais do benefício são apresentados antes de solicitar ativação.
- Consentimento deve ser dado pelo titular no fluxo correspondente. O operador não marca consentimento em nome dele apenas por cadastrar a família.
- Estados de cadastro, contrato, acesso e benefício são distintos. Conta cadastrada não equivale a benefício ativo.
- Credenciais temporárias são exibidas uma única vez, com troca obrigatória; não inventar obrigação de treinamento nem acesso clínico do vendedor.
- Preservar indicador de homologação com dados fictícios. Na operação real, não misturar registros demonstrativos nas métricas.

## Revisão Sol — decisões finais

### Prioridade 0 — necessária antes do primeiro uso

- Ajustar o cadastro essencial atual: somente nome do titular, CPF válido, telefone, vendedor responsável e origem são obrigatórios. E-mail, nascimento, endereço e dependentes permanecem opcionais até um benefício exigir esses dados.
- Implementar Origem como campo próprio e obrigatório, com `Cliente preexistente` e `Nova aquisição`. A atribuição ou troca de vendedor nunca altera a origem.
- Após criar um cliente, abrir o Customer 360 do identificador devolvido pelo backend. Não redirecionar para uma lista genérica nem preencher um detalhe com dados demonstrativos.
- Separar no contrato de tela os estados `cadastro`, `contrato`, `acesso` e `benefício`. Nenhum estado pode ser inferido a partir de outro.
- Substituir a navegação plana atual por grupos e permissões por perfil. Ações como autocadastro e segunda via pertencem aos respectivos contextos, não ao cabeçalho global.
- Toda métrica precisa distinguir `zero confirmado`, `sem dados` e `falha de leitura`. Dados fictícios só podem aparecer com o ambiente de homologação claramente identificado.

### Prioridade 1 — necessária para a apresentação funcional

- Início: usar as três métricas operacionais aprovadas e filas de trabalho com fonte, prioridade, responsável e ação clara. Diferenciar `acesso do vendedor pendente` de `acesso MobiMedical pendente`.
- Equipe comercial: trocar a ação principal de importação por `Novo vendedor`; entregar criação, edição, equipe, supervisor, carteira, conta ativa/suspensa e primeira senha pendente. A importação permanece em uma subseção administrativa.
- Contratos: fazer `Criar rascunho`, busca, filtros, detalhe, versões, aprovação interna e PDF funcionarem. Usar linguagem de negócio; detalhes técnicos de snapshots ficam fora da interface principal.
- Telemedicina: trocar IDs externos e termos de integração por linguagem operacional. Mostrar ações conforme o estado; `Reenviar acesso` só aparece depois de um acesso válido existir.
- Financeiro: manter as telas completas, com faixa persistente `Integração Paglog pendente` e explicação junto a toda ação indisponível. Não simular sucesso de cobrança, quitação, Pix ou boleto.

### Prioridade 2 — certificação de qualidade

- Validar a reorganização responsiva em 1280×720, tablet e 390px; o mock aprovado comprova somente o desktop largo.
- Verificar contraste WCAG AA, navegação por teclado, foco visível, zoom 200%, nomes acessíveis, mensagens de erro e leitura de status sem depender de cor.
- Fazer linhas de listas navegáveis por teclado e oferecer uma ação textual previsível, sem depender apenas do clique invisível na linha.

## Contrato mínimo para a interface

O frontend deve receber identificadores reais e campos independentes para `customerOrigin`, `responsibleSellerId`, `registrationStatus`, `contractStatus`, `accessStatus` e `benefitStatus`. Os nomes exatos podem seguir o domínio existente, mas a separação semântica é obrigatória. Ausência de valor, erro de carregamento e estado de negócio não podem compartilhar o mesmo valor visual.

## Responsividade e acessibilidade

Desktop 1440/1280: sidebar 232px, área fluida e margens 24–32px; conteúdo prioritário visível em 1280×720. Tablet: sidebar recolhível. Mobile 390px: coluna única, ação principal acessível, lista com nome/status/ação; demais campos no detalhe. Filtros em painel e sem scroll horizontal global. Testar teclado, foco, rótulos associados, contraste WCAG AA, zoom 200%, erros anunciados e status com texto além de cor. Alvos de toque de 44px sempre que possível.

## Handoff e controle de custo

Revisão Sol concluída uma vez sobre esta especificação, o mock e as telas existentes. Os achados priorizados estão incorporados acima; não refazer exploração visual salvo problema concreto durante a implementação.

Após escolha visual e revisão, Terra integra componentes, contratos de dados, rotas e autorização; Luna implementa grupos de telas em arquivos separados e outro Luna verifica fluxos/responsividade. Fixar tokens e componentes antes de distribuir páginas. Um integrador para arquivos compartilhados. Testes dirigidos por frente, suíte completa no candidato integrado. Não repetir auditorias completas nem compartilhar todo o histórico em cada tarefa.

## Aceite do design implementado

Conferir Início → cadastrar → consultar → editar; Equipe → criar → atribuir carteira → suspender; contrato → revisão → PDF; telemedicina → requisitos → solicitação → resultado. Conferir CPF duplicado, falha de rede, acesso negado, token expirado e dados vazios. Comparar screenshots desktop/mobile com a referência. Nenhum botão principal sem comportamento; nenhum sucesso fictício em operação persistente. Validar backend separadamente antes de declarar uso real.

## Próxima etapa

Implementar com Terra como integrador e Luna em frentes independentes, começando pelos tokens/componentes compartilhados, shell por perfil, cadastro/Customer 360 e gestão de vendedores. Não houve deploy nem mudança financeira, clínica ou na EVA nesta etapa.
