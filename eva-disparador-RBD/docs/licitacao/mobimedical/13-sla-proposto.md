# 13. SLA proposto

[← Índice](README.md) · Anterior: [Acessibilidade](12-acessibilidade.md) · Próximo: [Matriz de rastreabilidade](14-matriz-de-rastreabilidade.md)

> **Resumo.** Proposta de níveis de serviço para o contrato: o portal fica no ar pelo menos **99,5%** do tempo em cada
> mês (no máximo 3 h 36 min fora do ar num mês de 30 dias), problemas graves começam a ser tratados em até 30 minutos, e cada
> falha no cumprimento gera desconto na fatura. A medição é mensal e o relatório vai ao fiscal do contrato.
> Os valores seguem a prática de contratos públicos (não há percentual fixado em lei).

Base: Lei 14.133 art. 6º XXIII "f"/"g" e art. 144; referências PRODERJ (99,5%; crítico 30 min / 4 h) e MCTI (99,7%)
([cap. 2.2](02-requisitos-normativos.md#22-guias-federais-de-contratação-de-tic-referência-de-boa-prática-para-municípios)).

## 13.1 Escopo do serviço medido

| Serviço                                                                                     | Medido por este SLA                                      |
| ------------------------------------------------------------------------------------------- | -------------------------------------------------------- |
| Portal do paciente (cadastro, login, planos, pagamentos, dependentes, botão de atendimento) | Sim                                                      |
| Processamento de pagamentos (baixa e ativação após o aviso do Asaas)                        | Sim (prazo de processamento)                             |
| Entrega de OTP pelo WhatsApp                                                                | Sim (indicador, sem glosa — depende do WhatsApp)         |
| Consulta por vídeo e atendimento médico                                                     | **Não** — SLA da plataforma clínica (LSX), a ser anexado |
| Disponibilidade do Asaas e do WhatsApp/Meta                                                 | Não — fornecedores externos                              |

## 13.2 Disponibilidade

| Indicador                        | Meta                                                 | Medição                                                                                                               |
| -------------------------------- | ---------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------- |
| Disponibilidade mensal do portal | **≥ 99,5%**                                          | Monitor sintético externo a cada 1 min em `/readyz` e na página de login; minuto indisponível = 2 falhas consecutivas |
| Janela de manutenção programada  | até 4 h/mês, entre 0h e 6h (Brasília), aviso de 72 h | Não conta como indisponibilidade                                                                                      |

Fórmula: `Disponibilidade = (minutos do mês − minutos indisponíveis fora de manutenção) / (minutos do mês − manutenção) × 100`.

Fundamento técnico da meta: aplicação em EC2 com recuperação automática (SLA AWS de 99,5% por instância), snapshot diário e contingência documentada, e banco Supabase ([cap. 9.4](09-infraestrutura-e-operacao.md#94-conformidade-dos-provedores)).
Como o Supabase **só garante 99,9% no plano Enterprise** e não garante disponibilidade nos planos Pro/Team
([cap. 9.4](09-infraestrutura-e-operacao.md#94-conformidade-dos-provedores)), uma meta de **99,9%** só deve ser ofertada
com o projeto em Supabase Enterprise e a aplicação em 2 zonas (fase 2 do [cap. 9.9](09-infraestrutura-e-operacao.md#99-evolução-para-alta-disponibilidade-fase-2-se-o-edital-exigir)). Opção para editais que exijam mais: 99,9% condicionado a essa evolução.

## 13.3 Severidade e prazos de atendimento

| Severidade       | Definição                                                                                          | Início do atendimento | Solução ou contorno      | Comunicação ao fiscal |
| ---------------- | -------------------------------------------------------------------------------------------------- | --------------------- | ------------------------ | --------------------- |
| **S1 — Crítica** | Portal fora do ar, falha de login para todos, falha na baixa de pagamentos, incidente de segurança | 30 min (24×7)         | 4 h                      | Imediata e a cada 1 h |
| **S2 — Alta**    | Função importante indisponível para parte dos usuários (ex.: cadastro novo, dependentes)           | 2 h (24×7)            | 8 h                      | Em até 2 h            |
| **S3 — Média**   | Falha com contorno disponível                                                                      | 8 h úteis             | 3 dias úteis             | No relatório mensal   |
| **S4 — Baixa**   | Dúvida, ajuste de texto, melhoria                                                                  | 2 dias úteis          | Próxima versão planejada | No relatório mensal   |

Incidente com dado pessoal: além dos prazos acima, aviso ao município em até **24 h** e comunicação à ANPD/titulares em
3 dias úteis quando houver risco relevante ([cap. 8.8](08-lgpd.md#88-incidentes-de-segurança-com-dados-pessoais)).

## 13.4 Indicadores operacionais

| Indicador                                                       | Meta                                                                  |
| --------------------------------------------------------------- | --------------------------------------------------------------------- |
| Tempo entre o aviso de pagamento do Asaas e a ativação do plano | ≤ 5 min em 95% dos casos                                              |
| Tempo de resposta do portal (p95, páginas e API do BFF)         | ≤ 2 s                                                                 |
| Entrega de OTP pelo WhatsApp                                    | ≥ 95% em até 2 min (indicador, sem glosa)                             |
| Teste de restauração de backup                                  | 1 por trimestre, com relatório                                        |
| Correção de vulnerabilidade crítica conhecida                   | ≤ 72 h; alta ≤ 15 dias                                                |
| Recuperação de desastre                                         | RPO ≤ 5 min (com PITR) · RTO ≤ 4 h (banco) / ≤ 24 h (perda de região) |

## 13.5 Canais de suporte

| Canal                                      | Horário                       | Uso                          |
| ------------------------------------------ | ----------------------------- | ---------------------------- |
| Telefone/WhatsApp de plantão técnico       | 24×7 para S1 e S2             | Fiscal e equipe do município |
| E-mail de suporte                          | Horário comercial             | S3 e S4                      |
| Suporte ao cidadão no WhatsApp MobiMedical | Conforme contrato             | Dúvidas de uso               |
| Encarregado de dados                       | `juridico@mobimedical.com.br` | Pedidos LGPD                 |

Contatos definitivos: **a informar** na assinatura do contrato.

## 13.6 Glosas (descontos)

| Disponibilidade mensal | Desconto sobre a fatura mensal do serviço |
| ---------------------- | ----------------------------------------- |
| ≥ 99,5%                | 0%                                        |
| 99,0% a < 99,5%        | 5%                                        |
| 98,0% a < 99,0%        | 10%                                       |
| 95,0% a < 98,0%        | 20%                                       |
| < 95,0%                | 30% e possível sanção contratual          |

| Descumprimento de prazo     | Desconto                                |
| --------------------------- | --------------------------------------- |
| S1 fora do prazo de solução | 2% por hora excedente, até 10%          |
| S2 fora do prazo de solução | 1% por período de 8 h excedente, até 5% |

Teto de glosas: 30% da fatura mensal. Não há glosa quando a causa comprovada for: manutenção programada avisada,
indisponibilidade de fornecedor externo fora do controle da contratada (Asaas, WhatsApp/Meta, LSX — esta com SLA próprio),
força maior ou ação do próprio contratante.

## 13.7 Medição e relatório

- Relatório mensal ao fiscal até o 5º dia útil: disponibilidade (com dados brutos do monitor externo), incidentes por
  severidade com linha do tempo, indicadores 13.4, mudanças publicadas (SHAs) e plano de ação.
- O município pode ter acesso de leitura ao painel do monitor externo.
- Revisão dos níveis a cada 12 meses.
