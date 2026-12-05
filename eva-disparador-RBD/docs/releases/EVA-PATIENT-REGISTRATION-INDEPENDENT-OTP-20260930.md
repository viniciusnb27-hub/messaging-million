# Cadastro no portal com canal OTP independente — 2026-09-30

## Decisão confirmada

O proprietário escolheu o WhatsApp MobiMedical existente como remetente oficial
dos códigos de cadastro, com autorização independente da integração clínica.
A escolha do canal não autoriza enviar códigos, criar contas reais, ativar
consultas, modificar secrets ou publicar migrations/Functions em produção.

## Implementação e reconciliação

Base de integração: main `afad47272fc05c54ebab99d0908049a3d7f3d365`.
O cadastro direto foi reaproveitado seletivamente do PR #378 no head
`97ba1d048045035460539845a2f39b25e9565d19`, sem merge global do branch antigo.
O workflow de publicação foi reconciliado em três vias; os controles atuais de
produção e retirada do LLM foram preservados. Os locks e overrides atuais de
dependências foram mantidos, pois já incluem fast-uri 3.1.7.

A migration aditiva `20260930225524` substitui apenas o helper privado de rota
de cadastro. A seleção do remetente deixa de exigir `config.enabled` ou
`config.effect_mode='ACTIVE'`; a configuração clínica não é alterada.
Permanecem obrigatórios produto MOBIMEDICAL ativo, agente receptivo ativo da
mesma empresa, dispositivo Uazapi conectado, vínculo ativo com o agente,
atribuição vigente à mesma empresa e exatamente uma rota elegível. Ambiguidade
falha fechada. O helper permanece inacessível diretamente às roles da API.

O worker mantém autenticação interna/service-role e as duas flags próprias:
`EVA_PATIENT_SELF_REGISTRATION_ENABLED` e
`EVA_PATIENT_SELF_REGISTRATION_OTP_DELIVERY_ENABLED`. A configuração clínica
OFF/SHADOW não libera consultas nem provisionamento no provedor.

## Escopo funcional

O formulário permanece no site: dados e consentimento, código de telefone,
senha e entrada no portal. Confirmar o telefone não verifica o CPF nem concede
plano, benefício, vínculo clínico ou pronto atendimento. A conta básica e o
estado de integração pendente ficam separados dos direitos clínicos.

## Verificação e gates

- Testes de rota usam apenas fixtures sintéticos, sem mensagens/outbox, com rollback.
- Testes do worker usam mocks e devem provar flags desligadas e caller não autorizado.
- O reconciliador exige o conjunto exato de duas migrations deste domínio:
  `20260928180813` e `20260930225524`; versões extras falham fechadas.
- Exigir CI no novo SHA, pgTAP e revisão de tenant/auth antes de merge.
- Antes de produção, reconciliar o inventário remoto, fazer dry-run do escopo
  exato, publicar somente as Functions do manifesto e conferir secrets sem
  expor valores. Nenhuma história remota pode ser reparada ou reaplicada às cegas.
- Habilitar cadastro e entrega OTP requer autorização explícita e teste
  consentido com o remetente exato. A escolha do canal não substitui esse aceite.
- O retorno do P.A. é tratado separadamente no PR #381; seu deploy não autoriza
  enviar OTPs ou ativar este cadastro.
