# 2. Requisitos normativos

[← Índice](README.md) · Anterior: [Visão geral](01-visao-geral-e-escopo.md) · Próximo: [Arquitetura](03-arquitetura.md)

> **Resumo.** Licitações de software e telemedicina combinam exigências de quatro fontes: a lei de licitações
> (o que o edital e o termo de referência pedem), a LGPD (dado de saúde é dado sensível), o Conselho Federal de
> Medicina (regras da telemedicina) e boas práticas técnicas (ISO, OWASP, acessibilidade). Este capítulo lista o
> que cada uma pede e onde esta documentação responde. Pesquisa feita em 23/10/2026.

Legenda das fontes: **[V]** conferido no texto oficial · **[S]** fonte secundária · **[NC]** não confirmado, conferir antes de citar.

## 2.1 Lei 14.133/2021 — licitações e contratos

Fonte: <https://www.planalto.gov.br/ccivil_03/_ato2019-2022/2021/lei/l14133.htm> [V]

| Exigência                                                                                                                                                            | Dispositivo                                                               | Onde esta documentação responde                                                                                                                                                                      |
| -------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Estudo Técnico Preliminar (necessidade, requisitos, levantamento de mercado, solução como um todo, resultados)                                                       | art. 6º XX; art. 18 §1º I–XIII (obrigatórios I, IV, VI, VIII, XIII — §2º) | Insumos: caps. [1](01-visao-geral-e-escopo.md), [3](03-arquitetura.md), [11](11-escalabilidade-e-capacidade.md)                                                                                      |
| Termo de Referência: objeto, solução pelo ciclo de vida, requisitos, modelo de execução "até o seu encerramento", modelo de gestão, critérios de medição e pagamento | art. 6º XXIII, alíneas a–j                                                | Caps. [1](01-visao-geral-e-escopo.md), [9](09-infraestrutura-e-operacao.md), [13](13-sla-proposto.md)                                                                                                |
| Amostra / prova de conceito do licitante provisoriamente vencedor, com critérios objetivos previstos no edital                                                       | art. 17 §3º; art. 41 II                                                   | Roteiro de verificação no [termo](16-termo-de-avaliacao-e-homologacao.md#164-verificações-práticas-sugeridas-sem-efeito-em-produção) e ambiente de homologação ([cap. 10](10-qualidade-e-testes.md)) |
| Qualificação técnica por atestados (parcelas ≥ 4% do valor; quantitativo até 50%; serviço contínuo: até 3 anos)                                                      | art. 67, §§1º, 2º, 5º                                                     | Fora do escopo técnico (documento comercial)                                                                                                                                                         |
| Matriz de riscos                                                                                                                                                     | art. 6º XXVII; art. 22; art. 18 X                                         | Riscos técnicos e mitigação nos caps. [6](06-integracoes.md), [9](09-infraestrutura-e-operacao.md)                                                                                                   |
| Fiscalização com registro de ocorrências                                                                                                                             | art. 117                                                                  | Medição mensal e relatório do [SLA](13-sla-proposto.md)                                                                                                                                              |
| Remuneração vinculada ao desempenho (base para níveis de serviço e glosas)                                                                                           | art. 144                                                                  | [SLA](13-sla-proposto.md)                                                                                                                                                                            |

A lei não usa o termo "IMR" (instrumento de medição de resultado); ele vem de normas infralegais (IN SEGES 5/2017) [NC].
Jurisprudência do TCU sobre PoC: critérios objetivos e roteiro (Ac. 529/2018), acompanhamento pelos demais licitantes
(Ac. 1823/2017), PoC verifica a solução e não define requisitos (Ac. 2059/2017) —
<https://licitacoesecontratos.tcu.gov.br/5-4-1-2-amostra-e-prova-de-conceito/> [S]. Exigir certificação sem demonstrar
pertinência é irregular (Ac. 2129/2021) — <https://licitacoesecontratos.tcu.gov.br/4-1-3-requisitos-da-contratacao/> [S].

## 2.2 Guias federais de contratação de TIC (referência de boa prática para municípios)

| Norma                       | O que pede                                                                                                                                                                                                                                                                                                                          | Fonte                                                                                                                                                                                          |
| --------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| IN SGD/ME 94/2022           | Planejamento em 3 etapas (art. 9º); conteúdo mínimo do TR (art. 12); requisitos de segurança e privacidade (art. 16); modelo de gestão com métricas e níveis mínimos de serviço (art. 19 I); transição e encerramento: continuidade, entrega de documentação e bases, transferência de conhecimento, revogação de acessos (art. 35) | <https://www.gov.br/governodigital/pt-br/contratacoes-de-tic/legislacao/processo-de-contratacao-de-solucoes-de-tic-regido-pela-lei-ndeg-14-133-de-2021> [V]                                    |
| Portaria SGD/MGI 5.950/2023 | Dados em data center em território brasileiro (item 5.4.5); níveis mínimos de serviço, penalidades por indisponibilidade, sigilo, LGPD e propriedade dos dados (item 7.2.4)                                                                                                                                                         | <https://www.gov.br/governodigital/pt-br/contratacoes-de-tic/legislacao/modelo-de-contratacao-de-software-e-servicos-em-nuvem/vigentes/portaria-sgd-mgi-no-5-950-de-26-de-outubro-de-2023> [S] |

Essas normas obrigam o SISP federal; para municípios valem como referência, salvo adesão por norma local [S].
**Nenhuma norma fixa percentual de disponibilidade nem RPO/RTO**: os valores vêm de cada TR. Exemplos reais:
PRODERJ 99,5% com chamado crítico iniciado em 30 min e resolvido em 4 h
(<https://www.rj.gov.br/proderj/sites/default/files/arquivos-andamento/ACORDO%20DE%20NIVEL%20DE%20SERVICO_ANEXO%20IX_12.pdf>) [S];
MCTI 99,70% para serviços críticos com glosa escalonada (<https://k5wjimuivujmf4qkjnhqx0.mctic.gov.br/upd_blob/0217/217559.pdf>) [S].

## 2.3 Telemedicina

| Norma                                            | Exigência                                                                                                                                                   | Como a MobiMedical atende                                                                                                             |
| ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------- |
| Res. CFM 2.314/2022, art. 3º caput e §§1º–2º     | Guarda, integridade, confidencialidade, sigilo; registro em prontuário/S-RES que atenda integralmente ao NGS2, padrão ICP-Brasil ou outro legalmente aceito | O prontuário é da **LSX** (plataforma clínica). A EVA não grava conteúdo clínico. Certificação NGS2 da LSX: **a confirmar com a LSX** |
| art. 3º §4º                                      | Guarda terceirizada com responsabilidade contratualmente compartilhada                                                                                      | Contrato MobiMedical × LSX: **a confirmar** a cláusula                                                                                |
| art. 3º §6º                                      | Cópia do prontuário ao paciente                                                                                                                             | Pedido via DPO; a LSX emite ([cap. 8](08-lgpd.md))                                                                                    |
| art. 6º                                          | Teleconsulta; presencial como padrão-ouro                                                                                                                   | Portal informa que não substitui urgência/emergência (SAMU 192)                                                                       |
| art. 13                                          | Documentos com identificação do médico (CRM), assinatura ICP-Brasil                                                                                         | Emitidos pela LSX                                                                                                                     |
| art. 15                                          | Consentimento livre e esclarecido (TCLE) registrado                                                                                                         | Aceite versionado de Termos de Uso e Política, com hash do texto ([cap. 8](08-lgpd.md)); TCLE do ato médico na LSX: **a confirmar**   |
| art. 17                                          | Empresa com sede no Brasil, inscrição no CRM e responsável técnico médico                                                                                   | MOBIMEDICAL LTDA (Curitiba/PR). Inscrição no CRM-PR e RT: **a confirmar**                                                             |
| Lei 14.510/2022 (arts. 26-A a 26-H da Lei 8.080) | Consentimento, direito de recusa com garantia do presencial, confidencialidade                                                                              | Termos de Uso e Política de Privacidade versionados                                                                                   |

Fontes: Res. CFM 2.314/2022 — <https://sistemas.cfm.org.br/normas/visualizar/resolucoes/BR/2022/2314> [V];
Lei 14.510/2022 — <https://www.planalto.gov.br/ccivil_03/_ato2019-2022/2022/lei/l14510.htm> [V].

**Certificação SBIS/CFM (S-RES).** A Res. CFM 2.314 exige os _requisitos_ NGS2, não o _certificado_; exigir o
certificado restringe a competição e precisa de justificativa (o próprio edital PGJ-MG 2026 reconhece isso) [V].
Manual vigente: "Certificação 2021 – versão 5.2" [S]. Como a EVA não é o sistema de prontuário, a certificação,
se exigida, recai sobre a plataforma clínica.

## 2.4 Proteção de dados e segurança da informação

| Norma                                       | Exigência principal                                                                                                                                                                                                                                                                                         | Capítulo                                                   |
| ------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| LGPD (Lei 13.709/2018)                      | Princípios (art. 6º); bases legais (art. 7º); dado sensível de saúde (art. 11, II "f"; §4º); direitos do titular (art. 18); poder público (arts. 23, 26); registro de operações (art. 37); RIPD (art. 38); encarregado (art. 41); segurança desde a concepção (art. 46); comunicação de incidente (art. 48) | [8](08-lgpd.md), [7](07-seguranca.md)                      |
| Res. CD/ANPD 15/2024                        | Comunicar incidente com risco relevante à ANPD e ao titular em **3 dias úteis** (arts. 6º e 9º); critérios de risco (art. 5º); registro de incidentes (mín. 5 anos [NC])                                                                                                                                    | [8](08-lgpd.md)                                            |
| Lei 13.787/2018                             | Guarda de prontuário por **20 anos** (art. 6º); integridade, autenticidade, confidencialidade (art. 2º)                                                                                                                                                                                                     | [8](08-lgpd.md)                                            |
| ISO/IEC 27001:2022 / 27002:2022             | SGSI e controles do Anexo A (93 controles em 4 temas [NC])                                                                                                                                                                                                                                                  | [7](07-seguranca.md), [9](09-infraestrutura-e-operacao.md) |
| ISO/IEC 27701:2025                          | Gestão da privacidade (agora autônoma) [S]                                                                                                                                                                                                                                                                  | [8](08-lgpd.md)                                            |
| OWASP ASVS 5.0.0 (30/05/2025) e Top 10:2025 | Controles verificáveis; nível L2 recomendado para dado sensível                                                                                                                                                                                                                                             | [7](07-seguranca.md)                                       |

Fontes: LGPD — <https://www.planalto.gov.br/ccivil_03/_ato2015-2018/2018/lei/l13709.htm> [V];
Res. ANPD 15/2024 — <https://www.in.gov.br/en/web/dou/-/resolucao-cd/anpd-n-15-de-24-de-abril-de-2024-556243024> [V];
Lei 13.787/2018 — <https://www.planalto.gov.br/ccivil_03/_ato2015-2018/2018/lei/l13787.htm> [V];
ISO 27701:2025 — <https://www.dnv.com/news/2025/iso-iec-27701-standard-update-release/> [S];
OWASP ASVS — <https://asvs.owasp.org/> [V]; OWASP Top 10:2025 — <https://top10.owasp.org/2025/> [V].

A MobiMedical **não possui certificação ISO 27001 própria**. A infraestrutura usa provedores certificados
(AWS e Supabase; ver [cap. 9](09-infraestrutura-e-operacao.md#94-conformidade-dos-provedores)).

## 2.5 Qualidade de produto — ISO/IEC 25010:2023

Modelo com 9 características: adequação funcional, eficiência de desempenho, compatibilidade, capacidade de
interação (antiga usabilidade), confiabilidade, segurança, manutenibilidade, flexibilidade (antiga portabilidade)
e proteção (_safety_) [NC — nomes a conferir na norma; <https://www.iso.org/standard/78176.html>].
O [capítulo 10](10-qualidade-e-testes.md#103-mapa-iso-iec-25010) mapeia cada característica a evidências.

## 2.6 Acessibilidade

| Norma                          | Exigência                                                                      | Fonte                                                                            |
| ------------------------------ | ------------------------------------------------------------------------------ | -------------------------------------------------------------------------------- |
| Lei 13.146/2015 (LBI), art. 63 | Acessibilidade obrigatória em sítios de governo e de empresas com sede no país | <https://www.planalto.gov.br/ccivil_03/_ato2015-2018/2015/lei/l13146.htm> [V]    |
| Decreto 5.296/2004, art. 47    | Acessibilidade em portais da administração pública                             | <https://www.planalto.gov.br/ccivil_03/_ato2004-2006/2004/decreto/d5296.htm> [V] |
| e-MAG 3.1                      | Modelo de acessibilidade do governo (baseado em WCAG 2.0)                      | <https://emag.governoeletronico.gov.br/> [S]                                     |
| WCAG 2.2 (W3C, 12/12/2024)     | Critérios A/AA; editais costumam pedir "WCAG 2.1 AA / e-MAG"                   | <https://www.w3.org/TR/WCAG22/> [V]                                              |

Situação da MobiMedical: [capítulo 12](12-acessibilidade.md).

## 2.7 Continuidade e backup

ISO 22301:2019 define RPO e RTO a partir da análise de impacto (cláusula 8.2) [S]. Editais reais pedem backup
automático com redundância e restauração segura (PGJ-MG 2026) [V] e cópia de segurança em território nacional
(Portaria 5.950, item 5.4.5) [S]. Resposta: [capítulo 9](09-infraestrutura-e-operacao.md).

## 2.8 Interoperabilidade com o SUS

| Padrão                                           | O que é                                                                  | Situação          |
| ------------------------------------------------ | ------------------------------------------------------------------------ | ----------------- |
| RNDS (Portaria GM/MS 1.434/2020)                 | Rede Nacional de Dados em Saúde, em HL7 FHIR [S]                         | **Não integrada** |
| e-SUS APS / SISAB                                | Exportação da produção da atenção primária (Thrift/XML, layout LEDI) [S] | **Não integrada** |
| Programa SUS Digital (Portaria GM/MS 3.232/2024) | Interoperabilidade via RNDS como eixo [S]                                | —                 |

Nos três editais de telemedicina lidos (CIMOG/MG, Paulista/PE, PGJ-MG) não houve exigência explícita de RNDS,
e-SUS ou CNES, só "interoperabilidade" genérica [V]. Os registros clínicos ficam na LSX; uma integração
FHIR/RNDS dependeria da LSX e de credenciamento no DATASUS.

## 2.9 Exemplos reais de editais (PNCP)

| Edital                                                                            | O que exigiu                                                                                                                                                                                                |
| --------------------------------------------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| CIMOG — consórcio de Guaxupé/MG, telemedicina (PNCP 32308233000142/2025/41) [V]   | Atestados de telemedicina; suporte por gravidade; medição mensal de disponibilidade e tempo médio de resolução; interoperabilidade com prontuários municipais; CFM e LGPD. Sem PoC e sem percentual de SLA. |
| Paulista/PE — credenciamento 002/2026 (PNCP 09251115000123/2026/18) [V]           | Atestados de terceiros; contrato de 12 meses prorrogável.                                                                                                                                                   |
| PGJ-MG — PEP SaaS + telemedicina (PNCP 20971057000145/2026/137) [V]               | SBIS NGS2 estágio 3; ICP-Brasil; APIs REST documentadas; backup e restauração; correção crítica em 24 h; incidente comunicado em 72 h; implantação em 30 dias.                                              |
| Almirante Tamandaré/PR — PE 075/2025, prontuário eletrônico da rede municipal [S] | Edital de telemedicina não localizado; o TR do PE 075/2025 deve ser obtido no portal BNC/PNCP.                                                                                                              |

## Lacunas conhecidas

Itens que um edital pode pedir e que hoje **não** são atendidos ou não foram confirmados. Também listados na
[matriz](14-matriz-de-rastreabilidade.md).

1. Integração RNDS/e-SUS — inexistente.
2. Certificação SBIS NGS2 e ICP-Brasil — dependem da LSX (a confirmar).
3. Certificação ISO 27001 própria — inexistente (provedores são certificados).
4. Inscrição no CRM e responsável técnico médico da pessoa jurídica (CFM 2.314 art. 17) — a confirmar.
5. Auditoria de acessibilidade com ferramenta e usuários — não realizada ([cap. 12](12-acessibilidade.md)).
6. RIPD (art. 38 LGPD) formal — a elaborar ([cap. 8](08-lgpd.md)).
