# Captação por anúncio, landing page e site

[← Índice](README.md) · Anterior: [Dono e meio do lead](dono-e-meio-do-lead.md) · Próximo: [Cadastro da Eva na LSX](cadastro-eva-lsx.md)

Decisões do dono em 25/10/2026: o lead que vem de **anúncio, landing page ou site** deve ser atendido pela Eva **sozinha**, sem planilha e sem vendedor no meio, e o retorno de cada campanha deve ser medido.

**Legenda:** ✅ em produção · 🔨 em construção (não está na main; há sessões trabalhando em captação, landing page, conversões e retorno por campanha) · ❓ a confirmar.

## 1. O caminho do lead

```mermaid
flowchart TD
  A[Anúncio Meta ou Google] --> L[Landing page ou site]
  L --> F[Formulário ou WhatsApp]
  F --> E[Eva cria o lead]
  E --> O[Eva aborda no WhatsApp]
  O --> P[Cadastro no portal]
  P --> X[PIX e ativação]
  X --> R[Retorno para o anúncio]
```

| Etapa                         | O que acontece                                                                                      | Estado                                                    |
| ----------------------------- | --------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| Site                          | O botão de WhatsApp do site mobimedical.com.br abre o chip 01.                                      | ✅ no repositório do site; o redeploy na Vercel é do dono |
| Landing page                  | Página da campanha, ligada à Eva.                                                                   | 🔨                                                        |
| Lead de anúncio ou formulário | A Eva cria o lead com **meio, campanha e anúncio** gravados.                                        | 🔨                                                        |
| Abordagem                     | A Eva chama o lead no WhatsApp (ver abaixo).                                                        | ✅ funil SPIN geral. 🔨 roteiro específico de anúncio     |
| Cadastro e pagamento          | Portal com CPF, aceite dos Termos e PIX. O vendedor pode mandar só a cobrança padrão pelo WhatsApp. | ✅                                                        |
| Retorno para Meta e Google    | Eventos de lead, cadastro e venda voltam à plataforma para o anúncio aprender.                      | 🔨                                                        |
| Retorno por campanha          | Gasto em anúncios × vendas, por campanha.                                                           | 🔨                                                        |

## 2. Como a Eva aborda o lead

- **Rápido.** O lead de anúncio pediu contato: a Eva fala primeiro, logo, e se apresenta como assistente da MobiMedical.
- **Mesmo funil SPIN** do disparo: entender a situação, o problema, o impacto e a necessidade antes de oferecer o plano. A degustação (consulta grátis) é a porta de entrada.
- **Sem pressão e sem promessa fora dos Termos.** Proibido: link ou PIX montado à mão fora da cobrança padrão, "já está ativo" antes de pagar, desconto fora da tabela, NR-1.
- **Passa para uma pessoa** só com 5+ vidas, pedido do cliente ou impasse.
- **Opt-out vale sempre:** quem pedir para parar (SAIR, PARAR, "não quero mais receber") não recebe mais nada. Lead de anúncio fala só do que pediu. Ver [Segurança e LGPD](seguranca-e-lgpd.md).
- **Chip:** o envio sai do pool de chips da Eva, no ritmo por chip. Hoje só 1 chip está conectado. Envio de WhatsApp só liga com autorização do dono.

## 3. O que não muda

- A Eva **não paga anúncio** nem mexe em verba sozinha; campanha e orçamento são decisão do dono.
- Credenciais de Meta e Google ficam no Cofre, nunca nestes documentos.
- Nada de captação liga em produção sem o dono pedir.

## Pontos em aberto

1. ❓ Orçamento diário por campanha e quem aprova.
2. ❓ Quanto tempo a Eva insiste se o lead não responde (depende dos follow-ups, hoje desligados).
3. ❓ Texto final da landing e o aviso de consentimento do formulário (aprovação do advogado).
