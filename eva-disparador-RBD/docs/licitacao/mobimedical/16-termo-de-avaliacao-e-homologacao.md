# 16. Termo de avaliação técnica e homologação

[← Índice](README.md) · Anterior: [Glossário](15-glossario.md)

> Modelo para o engenheiro de software responsável pela avaliação. Preencha à mão ou em cópia digital,
> rubrique cada página e assine ao final. Este termo **não** substitui a prova de conceito (PoC) prevista
> no edital, quando houver; ele registra o que foi verificado na documentação e no sistema.

## 16.1 Identificação

| Campo                                           | Preenchimento                                                                                                              |
| ----------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------- |
| Objeto                                          | Plataforma de telemedicina MobiMedical (portal do paciente, contratação, pagamento, ativação clínica e consulta por vídeo) |
| Contratada                                      | MOBIMEDICAL LTDA — CNPJ 67.043.320/0001-08                                                                                 |
| Órgão / processo licitatório                    | .................................................. nº ....................                                                 |
| Versão avaliada (SHA da release, 40 caracteres) | ..........................................................................                                                 |
| Versão desta documentação (commit)              | ..........................................................................                                                 |
| Ambiente avaliado                               | ☐ Produção (somente leitura) ☐ Homologação ☐ Demonstração assistida                                                        |
| Período da avaliação                            | ..... / ..... / .......... a ..... / ..... / ..........                                                                    |

## 16.2 Avaliador

| Campo                                             | Preenchimento                                                                     |
| ------------------------------------------------- | --------------------------------------------------------------------------------- |
| Nome completo                                     | ..........................................................................        |
| Formação / título                                 | ..........................................................................        |
| Registro profissional (CREA/CFT/outro, se houver) | ..........................................................................        |
| CPF                                               | ........................................                                          |
| Vínculo com o órgão ou com a contratada           | ☐ Servidor ☐ Terceiro independente ☐ Contratada — descrever: .................... |
| Declaração de conflito de interesse               | ☐ Não há ☐ Há (descrever): ..................................................     |

## 16.3 Roteiro de verificação

Para cada item, marque **C** (conforme), **CR** (conforme com ressalva), **NC** (não conforme) ou **NA**
(não se aplica), e anote a evidência examinada (arquivo, tela, log, teste).

| #   | Área            | O que verificar                                                                                 | Referência                                                   | Resultado | Evidência / observação |
| --- | --------------- | ----------------------------------------------------------------------------------------------- | ------------------------------------------------------------ | --------- | ---------------------- |
| 1   | Escopo          | Funcionalidades descritas existem e funcionam como documentado                                  | [Cap. 1](01-visao-geral-e-escopo.md), [Cap. 4](04-fluxos.md) |           |                        |
| 2   | Normas          | Requisitos legais aplicáveis foram identificados e endereçados                                  | [Cap. 2](02-requisitos-normativos.md)                        |           |                        |
| 3   | Arquitetura     | Diagramas C4 correspondem à implantação real (`/readyz`, cabeçalhos, fornecedores)              | [Cap. 3](03-arquitetura.md)                                  |           |                        |
| 4   | Fluxos          | Cadastro com OTP, login com PIN, contratação, PIX, ativação, consulta, cancelamento e suspensão | [Cap. 4](04-fluxos.md)                                       |           |                        |
| 5   | Dados           | Dicionário corresponde ao banco; dados do paciente fora da API pública                          | [Cap. 5](05-modelo-de-dados.md)                              |           |                        |
| 6   | Integrações     | Contratos, autenticação de webhooks, idempotência e tratamento de falha                         | [Cap. 6](06-integracoes.md)                                  |           |                        |
| 7   | Segurança       | Autenticação, RLS, segredos, criptografia, logs; checklist ASVS                                 | [Cap. 7](07-seguranca.md)                                    |           |                        |
| 8   | LGPD            | Bases legais, retenção, direitos do titular, DPO, incidentes                                    | [Cap. 8](08-lgpd.md)                                         |           |                        |
| 9   | Operação        | Deploy por SHA, forward-fix, observabilidade, backup, RPO/RTO, continuidade                     | [Cap. 9](09-infraestrutura-e-operacao.md)                    |           |                        |
| 10  | Qualidade       | Estratégia de testes, execução do CI no SHA avaliado, evidências                                | [Cap. 10](10-qualidade-e-testes.md)                          |           |                        |
| 11  | Capacidade      | Estudo de carga compatível com a população do contratante                                       | [Cap. 11](11-escalabilidade-e-capacidade.md)                 |           |                        |
| 12  | Acessibilidade  | Conformidade declarada com e-MAG / WCAG 2.1 AA e lacunas                                        | [Cap. 12](12-acessibilidade.md)                              |           |                        |
| 13  | SLA             | Metas mensuráveis, forma de medição e penalidades                                               | [Cap. 13](13-sla-proposto.md)                                |           |                        |
| 14  | Rastreabilidade | Cada requisito tem evidência verificável                                                        | [Cap. 14](14-matriz-de-rastreabilidade.md)                   |           |                        |

## 16.4 Verificações práticas sugeridas (sem efeito em produção)

1. Abrir `https://crm.yattatecnologia.com/readyz` (o host do paciente não expõe rotas internas e responde 404) e
   conferir que o cabeçalho `X-EVA-Release` é igual ao SHA do item 16.1.
2. No GitHub, abrir a execução do CI (`ci.yml`) desse SHA e conferir que os jobs de testes, pgTAP e verificação de tipos passaram.
3. No portal, tentar entrar com CPF inexistente e conferir que a resposta não revela se o CPF existe.
4. Errar o PIN 5 vezes e conferir o bloqueio temporário.
5. Conferir os cabeçalhos HTTP (HSTS, CSP, `X-Content-Type-Options`, `Referrer-Policy`) com a ferramenta de desenvolvedor do navegador.
6. Ler a Política de Privacidade (`/privacidade`) e os Termos (`/termos`) e conferir versão e data.
7. Em ambiente de homologação, executar o fluxo completo com dados fictícios (cadastro → PIX de teste → ativação).

## 16.5 Ressalvas e não conformidades encontradas

| #   | Descrição | Gravidade (alta/média/baixa) | Prazo sugerido para correção |
| --- | --------- | ---------------------------- | ---------------------------- |
| 1   |           |                              |                              |
| 2   |           |                              |                              |
| 3   |           |                              |                              |

## 16.6 Parecer

☐ **Homologado** — a solução atende aos requisitos técnicos avaliados.

☐ **Homologado com ressalvas** — atende, condicionado à correção dos itens da seção 16.5 nos prazos indicados.

☐ **Não homologado** — não atende aos requisitos técnicos avaliados, pelos motivos da seção 16.5.

Observações finais:

..........................................................................................................

..........................................................................................................

## 16.7 Declaração e assinatura

Declaro que examinei a documentação técnica indicada no item 16.1 e o sistema no ambiente indicado, que as
conclusões acima refletem minha avaliação técnica independente, e que não tive acesso a dados pessoais de
pacientes além do estritamente necessário para a verificação.

Local e data: .................................................., ..... / ..... / ..........

Assinatura do avaliador: ..................................................................

Ciência da contratada (MOBIMEDICAL LTDA) — nome, cargo e assinatura:

..........................................................................................................
