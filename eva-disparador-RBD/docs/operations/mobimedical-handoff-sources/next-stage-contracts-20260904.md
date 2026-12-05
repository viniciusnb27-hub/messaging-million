# Contratos de integração — proposta de implementação, não APIs já existentes

Base conferida: `6c715213faa63392cfcd6cf24aa73624351c7074`. Este arquivo prepara a divisão da próxima etapa; não cria autoridade de produto, migrations, endpoints ou autorização de efeitos.

## Invariantes acordados para todos os agentes

- Identidade CLIENT/CRM e Supabase Auth existentes; beneficiário tem vínculo autorizado com titular e empresa. Nunca CPF livre como autorização.
- Finance V11 continua sendo o ledger; intenção de checkout é correlação, não um segundo recebível/ledger.
- Preço/cobertura vêm de oferta/política efetiva no servidor, nunca de valor editável no navegador. Modelo híbrido: assinatura e avulso; PA só conforme plano.
- Vendedor não ganha Finance administrativo; titular não ganha org.manage para gerir dependentes.
- Toda escrita clínica/financeira tem chave de idempotência, contexto, recibo e reconciliação. Estado incerto nunca vira sucesso ou repetição cega.
- Cancelamentos/estornos passam pela equipe; aprovar solicitação não equivale a provider ter executado.
- Campanha continua pausada mesmo que worker esteja disponível. Gate de clínica/financeiro não libera mensagens.

## Interfaces a fechar antes de implementar consumidores

| Operação de negócio, nome descritivo | Entrada confiável                                                                              | Saída/consumidor                                                           | Fonte a reutilizar                                                   |
| ------------------------------------ | ---------------------------------------------------------------------------------------------- | -------------------------------------------------------------------------- | -------------------------------------------------------------------- |
| Solicitar checkout                   | Contexto de empresa/vendedor/cliente, oferta vigente, beneficiário, aceite, chave de tentativa | Intenção e referência de recebível; próximo estado ou erro recuperável     | Contratos Sales V1 históricos, Finance V11 atual                     |
| Criar cobrança no provider           | Intenção validada pelo servidor e gate financeiro específico                                   | ID externo/URL apropriada, recibo ou UNKNOWN                               | Adapter do provedor financeiro oficial confirmado no código          |
| Receber e aplicar pagamento          | Identidade de conta/provider autenticada, evento durável, valor/moeda/referência verificados   | Aplicação transacional do recebível, benefício e intenção de sincronização | Ledger/receipt atual + inbox durável                                 |
| Provisionar beneficiário             | Benefício/cliente/vínculo autorizados, configuração LSX e chave idempotente                    | Provider binding e estado confirmado ou reconciliável                      | `eva_clinic_provider_bindings` e adapter clínico                     |
| Agendar atendimento                  | Beneficiário autorizado, cobertura, slot/horário/fuso rechecados, request e claim              | Consulta e recibo; sessão emitida separadamente                            | `eva_clinic_appointment_requests` e serviço `eva-clinic-appointment` |
| Entregar acesso clínico              | Consulta/PA elegível e ator autorizado                                                         | Sessão temporária no mecanismo oficialmente suportado para MobiMedical     | Contrato LSX a confirmar; não presumir iframe/proxy                  |

Os nomes acima são descritivos. Antes de criar RPC/Function, localizar o comando existente e registrar seu nome real no mapa. O integrador controla migrations/contratos; agentes não criam interfaces concorrentes.

## Matriz de falhas a implementar junto do código

1. Timeout anterior/posterior à aceitação externa → UNKNOWN ou falha comprovada, com reconciliação e sem dupla cobrança/consulta.
2. Evento duplicado/fora de ordem → processamento durável; não reduzir estado aplicado nem perder retry.
3. Conta/empresa/beneficiário/valor incompatíveis → bloqueio com razão, sem benefício ou efeito.
4. Estorno aprovado → compensação e atualização de elegibilidade segundo política; nunca reescrever histórico financeiro.
5. Clínica indisponível após pagamento → recebimento preservado, provisionamento pendente visível e fila de recuperação; sem alegar acesso ativo.
6. Paciente/dependente sem cobertura → explicação e caminho comercial autorizado; sem bypass por UI.

## Dependências externas que exigem prova

- Mecanismo oficial LSX para domínio/sala MobiMedical, retorno e câmera/microfone.
- Configuração/conta do provedor financeiro, políticas efetivas e homologação autorizada.
- Conteúdo/avaliações aprovados da Academy para vendas MobiMedical.

Reutilizar este quadro como base de interfaces e testes, conferindo nomes/assinaturas antes de escrever. Não iniciar produção ou chamadas reais ao fornecedor a partir deste documento.
