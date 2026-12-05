# 11. Escalabilidade e capacidade

[← Índice](README.md) · Anterior: [Qualidade e testes](10-qualidade-e-testes.md) · Próximo: [Acessibilidade](12-acessibilidade.md)

> **Resumo.** O sistema foi dimensionado em degraus: a aplicação cresce acrescentando contêineres, e o banco cresce
> trocando o tamanho da máquina gerenciada (alguns minutos, sem reescrever nada). Os limites reais não estão no banco,
> e sim no ritmo dos fornecedores (quantas ativações por minuto a clínica aceita, quantos códigos por minuto o WhatsApp
> entrega). Para um município, o ponto crítico é a **carga inicial de vidas**, que precisa ser feita em lotes.

## 11.1 Premissas do município de referência

| Item                                | Valor                                                                                           | Fonte                                                                  |
| ----------------------------------- | ----------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| População de Almirante Tamandaré/PR | ≈ 120 mil habitantes (Censo 2022)                                                               | IBGE — <https://cidades.ibge.gov.br/brasil/pr/almirante-tamandare> [S] |
| Cenário de estresse                 | **20×** a população de referência (≈ 2,4 milhões de vidas cadastráveis)                         | Estudo de escalabilidade (11.4)                                        |
| Perfil de uso por vida              | 2 acessos ao portal/mês, 1 cobrança/mês (ou fatura única do contratante), consultas sob demanda | `docs/empresa/bancos-de-dados.md` §5                                   |

## 11.2 Estado atual medido (23/10/2026)

| Recurso          | Medida                                                                       | Fonte                            |
| ---------------- | ---------------------------------------------------------------------------- | -------------------------------- |
| Banco            | 157 MB; 16 de 60 conexões; 100% das leituras em cache; ~142 s de CPU por dia | Auditoria do banco de 23/10/2026 |
| Máquina do banco | Supabase Micro (1 GB)                                                        | idem                             |
| Aplicação        | 1 réplica `eva-web` + 1 `eva-scheduler`                                      | Deploy atual                     |

## 11.3 Como cada camada escala

| Camada                       | Estratégia                                                                                   | Limite prático                                                  | Ação ao crescer                                                             |
| ---------------------------- | -------------------------------------------------------------------------------------------- | --------------------------------------------------------------- | --------------------------------------------------------------------------- |
| Borda (Traefik na instância) | Limite de taxa e TLS na própria EC2                                                          | Muito acima da demanda atual                                    | Fase 2: CloudFront/ALB + WAF                                                |
| `eva-web` (SSR + BFF)        | Sem estado (sessão no banco): escala vertical (tipo da EC2) na fase 1 e horizontal na fase 2 | `t4g.medium` usa ~95 MB de 4 GB hoje                            | Subir o tipo da instância; fase 2: réplicas em 2 zonas atrás de balanceador |
| `eva-scheduler`              | Uma instância ativa; workers idempotentes com _lease_                                        | Lote por chamada (inbox Asaas: 25 a 100 eventos)                | Aumentar lote e frequência                                                  |
| Postgres (Supabase)          | Vertical por degraus (Micro → Small → Medium → Large → XL…), pooler de conexões              | Large (8 GB) estimado suficiente para 60 mil clientes com folga | Troca de máquina em minutos; réplica de leitura para relatórios             |
| Supabase Auth                | Gerenciado; plano Pro inclui 100 mil usuários ativos/mês                                     | Acima disso, custo por usuário                                  | Ajustar plano                                                               |
| Edge Functions               | Gerenciado, escala por invocação                                                             | Cotas por plano                                                 | —                                                                           |
| **LSX (ativação de vidas)**  | Fila com lote e nova tentativa                                                               | **≈ 25 vidas/min** medidos                                      | Lote noturno; acordo de vazão com a LSX                                     |
| **Asaas (eventos)**          | Inbox + worker                                                                               | **≈ 25 eventos/min** por rodada medidos                         | Aumentar lote/frequência; fatura única do contratante reduz eventos         |
| **WhatsApp (OTP)**           | Outbox por chip                                                                              | **≈ 10 OTP/min por chip** medidos                               | Mais chips na rota de OTP; ritmo por chip                                   |

Gargalos medidos: relatório de escala 60 mil (`ESCALA-60MIL-RELATORIO.md`, PR #546), resumidos em
`docs/empresa/bancos-de-dados.md` §5.

## 11.4 Estudo de escalabilidade 20× Almirante Tamandaré

O estudo de carga e capacidade específico para este edital fica em `docs/qualidade/` (produzido em paralelo a esta
documentação e versionado no mesmo repositório). O avaliador deve anexar a versão do estudo correspondente ao SHA avaliado.

## 11.5 Implicações para o contrato

1. **Carga inicial de vidas pelo município:** a 25 vidas/min, 120 mil vidas levariam cerca de 80 horas de ativação
   contínua na LSX. Proposta: importação em lotes noturnos ao longo de 1 a 2 semanas, com relatório diário de progresso,
   ou acordo de vazão maior com a LSX antes da implantação.
2. **Cobrança:** em contrato com o município, uma fatura única mensal (pós-pago) substitui um PIX por vida, eliminando o
   gargalo de eventos do Asaas.
3. **OTP:** o pico de cadastro (ex.: campanha de lançamento) deve ser planejado com chips suficientes na rota de OTP;
   o login por CPF + PIN não depende do WhatsApp.
4. **Banco:** começar o contrato na máquina **Small** ou **Medium** com PITR, subindo por gatilho (CPU > 70% ou conexões
   > 70% por 7 dias).
5. **Consultas simultâneas:** a capacidade de atendimento médico (médicos disponíveis, salas de vídeo) é da LSX e deve
   constar do contrato MobiMedical × LSX com número mínimo de atendimentos simultâneos e tempo máximo de espera.
