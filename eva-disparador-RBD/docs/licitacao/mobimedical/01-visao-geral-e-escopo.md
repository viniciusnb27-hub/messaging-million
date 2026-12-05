# 1. Visão geral e escopo

[← Índice](README.md) · Próximo: [Requisitos normativos](02-requisitos-normativos.md)

## 1.1 Em uma frase

A **MobiMedical** é um serviço de **telemedicina por assinatura**: o cidadão se cadastra pelo celular, confirma o
telefone com um código enviado pelo WhatsApp, escolhe um plano, paga por PIX e passa a ter **pronto atendimento
médico por vídeo**, para si e para seus dependentes, na plataforma clínica da parceira **LSX**.

## 1.2 Para quem é este documento

| Leitor                             | O que procurar                                                                                                                               |
| ---------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------- |
| Engenheiro avaliador / homologador | Tudo; começar pela [matriz de rastreabilidade](14-matriz-de-rastreabilidade.md) e assinar o [termo](16-termo-de-avaliacao-e-homologacao.md). |
| Gestor do contrato (fiscal)        | Este capítulo, [SLA](13-sla-proposto.md), [LGPD](08-lgpd.md), [operação](09-infraestrutura-e-operacao.md).                                   |
| Comissão de licitação / jurídico   | [Requisitos normativos](02-requisitos-normativos.md), [LGPD](08-lgpd.md), [termo](16-termo-de-avaliacao-e-homologacao.md).                   |
| Equipe de TI do município          | [Arquitetura](03-arquitetura.md), [integrações](06-integracoes.md), [segurança](07-seguranca.md).                                            |

Cada capítulo começa com um resumo em linguagem simples e depois traz o detalhe técnico, com o caminho do
arquivo no repositório que comprova cada afirmação. Termos técnicos estão no [glossário](15-glossario.md).

## 1.3 Quem é quem

| Papel                            | Quem                                                                                                                                                |
| -------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------- |
| Contratada / controladora (LGPD) | **MOBIMEDICAL LTDA**, CNPJ 67.043.320/0001-08, Curitiba/PR. Fatura o serviço e assina Termos e Política.                                            |
| Desenvolvedora da plataforma     | **Yatta Tecnologia** (Grupo Yatta), dona do sistema EVA, onde o portal do paciente é construído.                                                    |
| Plataforma clínica (operadora)   | **LSX** (`portal.mobimedical.com.br`): prontuário, médicos, sala de vídeo, agenda.                                                                  |
| Pagamentos                       | **Asaas** (instituição de pagamento): PIX e assinatura mensal.                                                                                      |
| Mensageria                       | **WhatsApp** via provedor **UAZAPI**: código de acesso (OTP), avisos de segurança e atendimento.                                                    |
| Infraestrutura                   | **AWS**, região `sa-east-1` (São Paulo): servidor de aplicação em contêineres Docker e **Supabase** (Postgres gerenciado, também na AWS São Paulo). |
| Encarregado de dados (DPO)       | Ederson Romualdo da Costa Junior — `juridico@mobimedical.com.br`.                                                                                   |

## 1.4 O que está dentro do escopo

| Módulo                         | O que entrega                                                                                                 |
| ------------------------------ | ------------------------------------------------------------------------------------------------------------- |
| Portal do paciente (web móvel) | Cadastro, login, aceite de Termos/Política, planos, pagamentos, dependentes, acesso à consulta, cancelamento. |
| Autenticação do paciente       | CPF + código de uso único (OTP) pelo WhatsApp + PIN de 4 dígitos da conta; bloqueio por tentativas.           |
| Contratação e cobrança         | Catálogo de planos aprovados, contrato com versão de termos, PIX/assinatura no Asaas, baixa automática.       |
| Ativação clínica               | Sincronização do estado financeiro com a LSX: ativa, suspende ou inativa a vida do paciente.                  |
| Consulta por vídeo             | Abertura de sessão de pronto atendimento na LSX por link mágico de uso único.                                 |
| Atendimento no WhatsApp        | Agente de atendimento que orienta e direciona ao portal (nunca envia link de pagamento).                      |
| Operação e governança          | Painel interno (CRM EVA) para a equipe MobiMedical: clínica, planos, financeiro, integrações, auditoria.      |

## 1.5 O que está fora do escopo

- **Prontuário eletrônico e ato médico**: são da LSX. A EVA não grava anamnese, diagnóstico, prescrição ou
  atestado; guarda só o vínculo, o estado do plano e comprovantes de que a sessão aconteceu (hash).
- **Urgência e emergência**: telemedicina não substitui o SAMU 192; o portal informa isso.
- Outros produtos do Grupo Yatta (CRM de vendas, franquias, MobiPedidos, FreeMobi, Academy) e regras comerciais
  (comissões, preços de revenda) **não fazem parte deste documento**.
- Integração com RNDS / e-SUS APS: **não existe hoje**. Ver lacunas em [requisitos normativos](02-requisitos-normativos.md#lacunas-conhecidas).

## 1.6 Visão de uso (jornada do cidadão)

```mermaid
flowchart LR
  A[Cidadão abre o portal no celular] --> B[Informa nome, CPF e celular]
  B --> C[Recebe código no WhatsApp e confirma]
  C --> D[Cria PIN de 4 dígitos]
  D --> E[Aceita Termos de Uso e Política de Privacidade]
  E --> F[Escolhe o plano]
  F --> G[Paga por PIX]
  G --> H[Asaas confirma o pagamento]
  H --> I[Vida ativada na LSX]
  I --> J[Pronto atendimento por vídeo, 24 h]
  J --> K[Inclui dependentes / cancela / troca PIN]
```

## 1.7 Endereços

| Endereço                         | Para quê                                                                                                                   | Situação                                            |
| -------------------------------- | -------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------- |
| `paciente.yattatecnologia.com`   | Portal do paciente (produção)                                                                                              | Em produção                                         |
| `app.mobimedical.com.br`         | Novo endereço do portal com a marca MobiMedical                                                                            | Em preparação (configurável por `EVA_PATIENT_HOST`) |
| `portal.mobimedical.com.br`      | Plataforma clínica LSX (sala de vídeo, prontuário)                                                                         | Operada pela LSX                                    |
| `crm.yattatecnologia.com`        | Painel interno da equipe (EVA)                                                                                             | Em produção                                         |
| `crm.yattatecnologia.com/readyz` | Saúde pública do serviço e SHA da versão no ar (cabeçalho `X-EVA-Release`); no host do paciente a rota não é exposta (404) | Em produção                                         |

## 1.8 Situação em 23/10/2026

- Vendas abertas desde 19/10/2026. Base de pacientes ainda pequena; o volume real está começando.
- Banco de produção com RLS em 100% das tabelas de `public`; dados do paciente isolados no schema `private`.
- Releases imutáveis por SHA com prévia (dry-run) e aplicação separadas; regra de **forward-fix** (sem rollback).
- Itens em aberto conhecidos estão listados, sem maquiagem, em cada capítulo e consolidados na
  [matriz de rastreabilidade](14-matriz-de-rastreabilidade.md).
