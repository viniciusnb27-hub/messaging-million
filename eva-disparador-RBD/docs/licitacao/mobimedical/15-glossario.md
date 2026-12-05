# 15. Glossário

[← Índice](README.md) · Anterior: [Matriz de rastreabilidade](14-matriz-de-rastreabilidade.md) · Próximo: [Termo de avaliação](16-termo-de-avaliacao-e-homologacao.md)

| Termo                      | Significado                                                                                                                                                                    |
| -------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| **Asaas**                  | Instituição de pagamento que gera o PIX e a assinatura mensal e avisa a EVA por webhook quando o pagamento entra.                                                              |
| **ASVS**                   | _Application Security Verification Standard_ da OWASP: lista de controles de segurança verificáveis, em 3 níveis.                                                              |
| **Baixa**                  | Registro de que uma parcela foi paga (pagamento conciliado com a parcela do contrato).                                                                                         |
| **BFF**                    | _Backend for Frontend_: a parte servidor do portal (Node, TanStack Start) que fala com o banco em nome do navegador. O navegador do paciente nunca acessa o banco diretamente. |
| **C4**                     | Modelo de diagramas de arquitetura em níveis: Contexto, Contêineres, Componentes (e Código).                                                                                   |
| **Proxy reverso**          | Servidor na frente da aplicação: termina HTTPS, aplica cabeçalhos de segurança e limite de taxa.                                                                               |
| **CI**                     | Integração contínua (GitHub Actions): roda testes, verificação de tipos, migrations em banco descartável e pgTAP em todo PR.                                                   |
| **Controlador / Operador** | Papéis da LGPD: o controlador decide o tratamento (MobiMedical); o operador trata em nome dele (AWS, Supabase, Asaas, LSX, provedor WhatsApp).                                 |
| **DEFINER / INVOKER**      | Modos de execução de funções no Postgres. INVOKER roda com as permissões de quem chama; DEFINER com as do dono da função (exige `search_path` fixo e GRANT restrito).          |
| **Dependente**             | Pessoa incluída no plano familiar do titular, que ganha acesso próprio ao portal.                                                                                              |
| **DPO / Encarregado**      | Pessoa indicada pelo controlador para ser o canal com titulares e com a ANPD (art. 41 da LGPD).                                                                                |
| **Edge Function**          | Função serverless (Deno) do Supabase: webhooks, workers e integrações com Asaas, LSX e WhatsApp.                                                                               |
| **Entitlement**            | Direito de uso registrado no banco (ex.: "pronto atendimento válido até DD/MM").                                                                                               |
| **Feature flag**           | Chave liga/desliga. Todo efeito externo (WhatsApp, cobrança, LSX) nasce desligado e só liga com autorização do dono.                                                           |
| **Forward-fix**            | Política de correção em produção: corrige-se com um commit novo e uma versão nova; não se volta a versão antiga.                                                               |
| **Hash**                   | Resumo criptográfico de mão única. Usado para guardar OTP, PIN, IP e CPF de forma que não se possa recuperar o valor original.                                                 |
| **Idempotência**           | Propriedade de uma operação que, repetida, não duplica efeito (ex.: o mesmo webhook do Asaas chegando duas vezes).                                                             |
| **LSX**                    | Empresa parceira que opera a plataforma clínica MobiMedical (médicos, prontuário, sala de vídeo).                                                                              |
| **Migration**              | Arquivo SQL versionado que altera o banco. Só aditivas ou compensatórias.                                                                                                      |
| **OTP**                    | _One-Time Password_: código de uso único enviado por WhatsApp, com validade curta e limite de tentativas.                                                                      |
| **PA**                     | Pronto atendimento: consulta por vídeo sob demanda, sem agendamento.                                                                                                           |
| **pgTAP**                  | Framework de testes unitários dentro do Postgres; testa RLS, funções e regras de negócio no próprio banco.                                                                     |
| **PIN**                    | Senha numérica de 4 dígitos (combinações triviais recusadas) criada pelo paciente, guardada com hash lento (bcrypt) + _pepper_ fora do banco.                                  |
| **PITR**                   | _Point-in-Time Recovery_: recuperação do banco para qualquer instante dentro da janela contratada.                                                                             |
| **Portal do paciente**     | Aplicação web, feita para celular, onde o cidadão se cadastra, paga e acessa a consulta.                                                                                       |
| **Release / SHA**          | Versão publicada, identificada pelo hash de 40 caracteres do commit no Git. A imagem Docker leva o SHA como etiqueta.                                                          |
| **RLS**                    | _Row Level Security_: regra no banco que decide, linha a linha, quem pode ler ou alterar cada registro.                                                                        |
| **RPO / RTO**              | Perda máxima de dados aceitável (RPO) e tempo máximo para voltar ao ar (RTO) depois de um desastre.                                                                            |
| **Schema `private`**       | Área do banco sem acesso pela API pública; só funções do servidor (service_role) leem. Guarda dados do paciente e segredos.                                                    |
| **SLA**                    | Acordo de nível de serviço: disponibilidade, prazos de atendimento e penalidades.                                                                                              |
| **Supabase**               | Plataforma gerenciada com Postgres 17, autenticação, Edge Functions e cofre (Vault), na AWS São Paulo.                                                                         |
| **UAZAPI**                 | Provedor de conexão com o WhatsApp usado pela EVA para enviar o OTP e mensagens de atendimento.                                                                                |
| **Vault**                  | Cofre de segredos do Supabase (ex.: chave da API do Asaas), lido só por funções do banco.                                                                                      |
| **Vida**                   | Cada pessoa coberta por um plano (titular ou dependente). É a unidade de ativação na LSX.                                                                                      |
| **Webhook**                | Chamada HTTP que um fornecedor faz para a EVA avisando um evento (pagamento recebido, consulta concluída).                                                                     |
