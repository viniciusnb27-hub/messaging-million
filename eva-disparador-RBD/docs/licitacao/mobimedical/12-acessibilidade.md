# 12. Acessibilidade

[← Índice](README.md) · Anterior: [Escalabilidade e capacidade](11-escalabilidade-e-capacidade.md) · Próximo: [SLA proposto](13-sla-proposto.md)

> **Resumo.** O portal foi feito para celular, em português, com textos curtos e componentes que leitores de tela
> entendem. Mas **ainda não passou por uma auditoria formal de acessibilidade** (ferramenta automática + teste com
> pessoas com deficiência). Este capítulo diz o que já existe, o que falta e o compromisso para fechar a lacuna.

Referências: LBI art. 63; Decreto 5.296/2004 art. 47; e-MAG 3.1; WCAG 2.1/2.2 nível AA ([cap. 2.6](02-requisitos-normativos.md#26-acessibilidade)).

## 12.1 O que existe (verificado no código)

| Item                                                            | Situação                                                                           | Evidência                                                         |
| --------------------------------------------------------------- | ---------------------------------------------------------------------------------- | ----------------------------------------------------------------- |
| Idioma da página declarado                                      | ✅ `lang="pt-BR"`                                                                  | `src/routes/__root.tsx:131`                                       |
| Componentes acessíveis                                          | ✅ Radix UI (diálogos, abas, seleção, interruptores com papéis e foco gerenciados) | `package.json`                                                    |
| Atributos ARIA e papéis                                         | ✅ ≈ 120 atributos `aria-*` e ≈ 80 `role` no portal                                | `src/components/patient/`, `src/pages/ClientHealthPortalPage.tsx` |
| Movimento reduzido                                              | ✅ `@media (prefers-reduced-motion: reduce)`                                       | `src/pages/patient-portal.css:955`                                |
| Layout responsivo / zoom                                        | ✅ Pensado para celular; sem bloqueio de zoom                                      | `src/pages/patient-portal.css`                                    |
| Autenticação acessível (WCAG 2.2 3.3.8)                         | ◐ OTP pode ser colado; PIN numérico curto; sem quebra-cabeça cognitivo             | `src/components/patient/PatientNativeAuth.tsx`                    |
| Mensagens de erro em texto                                      | ✅ Mensagens explícitas, sem depender só de cor                                    | idem                                                              |
| Indicador de foco visível                                       | ◐ Poucas regras próprias de `:focus`; depende do padrão do navegador e do Radix    | `src/pages/patient-portal.css`                                    |
| Contraste                                                       | ◐ Não medido formalmente; existem textos de 11–13 px em pontos da interface        | `src/pages/patient-portal.css:1130, 1492`                         |
| Teste automatizado de acessibilidade (axe/Lighthouse) no CI     | ✖ Não existe                                                                       | —                                                                 |
| Auditoria com usuários (leitor de tela NVDA/TalkBack/VoiceOver) | ✖ Não realizada                                                                    | —                                                                 |
| Selo/símbolo de acessibilidade (LBI art. 63 §1º)                | ✖ Não exibido                                                                      | —                                                                 |
| Consulta por vídeo                                              | Na plataforma LSX — acessibilidade **a confirmar com a LSX**                       | —                                                                 |

## 12.2 Mapa resumido e-MAG 3.1

| Seção e-MAG                                                       | Situação                                                                                            |
| ----------------------------------------------------------------- | --------------------------------------------------------------------------------------------------- |
| 1. Marcação (HTML semântico, ordem lógica, idioma)                | ◐ Idioma ✅; semântica a validar com ferramenta                                                     |
| 2. Comportamento (teclado, foco, sem limite de tempo surpresa)    | ◐ Teclado via Radix; bloqueio por inatividade de 15 min avisa e pede PIN (necessário por segurança) |
| 3. Conteúdo/informação (títulos, links claros, linguagem simples) | ✅ Português simples; títulos por seção                                                             |
| 4. Apresentação/design (contraste, redimensionamento)             | ◐ Contraste não medido                                                                              |
| 5. Multimídia                                                     | — Portal sem vídeo próprio                                                                          |
| 6. Formulários (rótulos, erros, instruções)                       | ◐ Rótulos e mensagens presentes; validar associação rótulo–campo                                    |

## 12.3 Compromisso de adequação (proposta para o contrato)

| Etapa | Entrega                                                                                                          | Prazo após assinatura |
| ----- | ---------------------------------------------------------------------------------------------------------------- | --------------------- |
| 1     | Varredura automática (axe-core + Lighthouse) de todas as telas do portal, relatório e correção dos itens nível A | 30 dias               |
| 2     | Teste no CI (falha se aparecer violação nova de nível A/AA)                                                      | 45 dias               |
| 3     | Auditoria manual WCAG 2.1 AA / e-MAG com leitor de tela em Android e iOS, e correções                            | 90 dias               |
| 4     | Declaração de acessibilidade publicada no portal e símbolo de acessibilidade                                     | 90 dias               |
| 5     | Confirmação da acessibilidade da sala de vídeo com a LSX                                                         | 90 dias               |
