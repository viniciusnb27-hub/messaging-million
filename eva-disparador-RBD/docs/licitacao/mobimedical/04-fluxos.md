# 4. Fluxos

[← Índice](README.md) · Anterior: [Arquitetura](03-arquitetura.md) · Próximo: [Modelo de dados](05-modelo-de-dados.md)

> **Resumo.** Sete fluxos cobrem a vida do paciente: cadastrar-se (com código no WhatsApp), entrar (CPF + PIN),
> contratar um plano, pagar por PIX (o sistema percebe o pagamento sozinho e ativa a pessoa na clínica), fazer a
> consulta por vídeo, cancelar e ser suspenso por falta de pagamento. Em todos, o sistema protege contra
> repetição (clicar duas vezes não cobra duas vezes) e contra adivinhação (tentativas limitadas).

Os limites numéricos citados são os valores do código em 23/10/2026; o arquivo de origem está ao lado de cada um.

## 4.1 Cadastro com OTP pelo WhatsApp

```mermaid
sequenceDiagram
  autonumber
  actor P as Paciente
  participant W as Portal (navegador)
  participant B as BFF (eva-web)
  participant F as Edge: self-registration
  participant D as Postgres (private)
  participant Q as Worker OTP
  participant Z as WhatsApp (UAZAPI)
  P->>W: nome, CPF, celular, aceite de consentimento
  W->>B: POST /registration/start
  B->>B: cookie __Host-eva-patient-registration (600 s)
  B->>F: start (cabeçalho interno)
  F->>D: cria desafio (CPF e telefone só em hash, limites por IP, CPF e telefone)
  F->>D: grava mensagem na outbox (idempotente)
  Q->>D: reivindica mensagem pendente
  Q->>Z: envia código de 6 dígitos
  Q->>D: marca entregue / falhou / incerto
  P->>W: digita o código
  W->>B: POST /registration/complete
  B->>F: verifica OTP (hash), conclui cadastro
  F->>D: cria conta, vínculo e consentimento
  B-->>W: sessão selada (cookies HttpOnly)
  W->>P: pede criação do PIN
```

| Regra                              | Valor                                                      | Origem                                                                    |
| ---------------------------------- | ---------------------------------------------------------- | ------------------------------------------------------------------------- |
| Validade do desafio                | 10 min                                                     | `supabase/migrations/20260928180813_eva_patient_self_registration.sql:32` |
| Tentativas de verificação          | até 5                                                      | idem, l.24                                                                |
| Reenvios                           | até 3, com intervalo de 60 s                               | idem, l.177, 223                                                          |
| Limite por hora                    | 10 por IP, 3 por CPF, 3 por telefone                       | idem, l.243-247                                                           |
| Resposta quando o CPF já tem conta | neutra (`CPF_IN_USE` só depois de OTP no próprio celular)  | `supabase/functions/eva-patient-self-registration-complete`               |
| Entrega incerta                    | nunca é reenviada automaticamente (evita código duplicado) | `supabase/functions/eva-patient-first-access-otp-worker/index.ts:124-129` |

## 4.2 Login com CPF + PIN e com OTP

```mermaid
sequenceDiagram
  autonumber
  actor P as Paciente
  participant B as BFF
  participant D as Postgres (private)
  participant A as Supabase Auth
  participant Z as WhatsApp
  P->>B: POST /pin/login (CPF, PIN de 4 dígitos)
  B->>D: reserva tentativa (limites por CPF e por IP)
  D-->>B: hash do PIN (HMAC com pepper + bcrypt)
  alt PIN correto
    B->>A: sessão nativa (senha derivada do PIN, nunca armazenada)
    B->>D: sessão cifrada AES-256-GCM em eva_patient_auth_devices
    B-->>P: cookies __Host- (HttpOnly, Secure, SameSite=Strict)
    opt aparelho novo
      B->>Z: aviso "novo acesso à sua conta"
    end
  else PIN errado
    B->>D: registra falha, bloqueio temporário ao atingir o limite
    B-->>P: mensagem neutra
  end
  Note over P,B: Alternativa: "entrar com código" — /otp/request (202 neutro) e /otp/verify
```

| Regra                      | Valor                                                                           | Origem                                                                         |
| -------------------------- | ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| PIN                        | 4 dígitos; recusa repetidos, sequências, pares, anos e padrões comuns           | `src/lib/patient-pin-policy.ts`                                                |
| Bloqueio por CPF           | 5 erros em 15 min (temporário); 10 erros em 24 h (prolongado)                   | `supabase/migrations/20261018010000_eva_patient_account_pin_login.sql:101-105` |
| Bloqueio por IP            | 30 falhas/h                                                                     | idem, l.178-182                                                                |
| OTP de login               | 10 min, 5 tentativas; por hora: 3 por identificador, 5 por navegador, 20 por IP | `supabase/migrations/20261004045830_*_bff.sql:39-51, 227-231`                  |
| Resposta de `/otp/request` | sempre 202, sem esperar o envio (não revela se o CPF existe)                    | `src/lib/patient-auth-server.ts`                                               |
| Inatividade                | tela travada após 15 min; destravar exige PIN                                   | `private.eva_patient_auth_devices.unlocked_until`                              |
| Aparelho confiável         | 30 dias                                                                         | `src/lib/patient-auth-server.ts`                                               |
| Troca de PIN               | exige OTP verificado nos últimos 10 min; aviso no WhatsApp                      | idem                                                                           |
| "Esqueci meu PIN"          | novo PIN via OTP no celular cadastrado                                          | `src/components/patient/PatientNativeAuth.tsx:640-652`                         |

## 4.3 Contratação do plano

```mermaid
sequenceDiagram
  autonumber
  actor P as Paciente
  participant B as BFF
  participant D as Postgres
  participant C as Edge: eva-patient-plan-checkout
  participant S as Asaas
  P->>B: aceita Termos (versão + hash do texto) e Política
  B->>D: grava aceites (append-only)
  P->>B: escolhe plano aprovado
  B->>C: checkout (idempotency_key uuid)
  C->>D: eva_patient_plan_prepare → contrato draft + parcela 1
  C->>D: claim (reserva o efeito externo)
  C->>S: busca ou cria cliente, cria assinatura mensal
  C->>S: obtém QR Code PIX da 1ª cobrança
  alt resposta clara
    C->>D: finish (CREATED) com IDs do Asaas
    C-->>P: QR Code + copia-e-cola + validade
  else timeout / resposta ambígua
    C->>D: UNKNOWN (efeito externo possível)
    C-->>P: "pagamento em verificação"
    C->>S: reconciliação por externalReference
  end
```

- Só ofertas **aprovadas e vinculadas ao portal** aparecem (`private.eva_patient_plan_offer_terms`).
- O contrato guarda a versão dos Termos aceita (`eva_finance_contracts.terms_version_id`) e um retrato imutável da oferta (`commercial_snapshot`).
- O efeito no Asaas só acontece com `EVA_ASAAS_CHECKOUT_ENABLED` e autorização (`supabase/functions/_shared/finance-sale-checkout-command.ts:36-42`).
- Falha ao gerar o QR não altera o estado; o portal oferece "Gerar PIX" novamente.

## 4.4 PIX → baixa → ativação na LSX

```mermaid
sequenceDiagram
  autonumber
  participant S as Asaas
  participant H as Edge: asaas-webhook
  participant D as Postgres
  participant K as eva-scheduler
  participant I as Edge: asaas-payment-inbox-worker
  participant L as LSX
  S->>H: PAYMENT_RECEIVED (cabeçalho asaas-access-token)
  H->>H: compara token em tempo constante (antes de ler o corpo)
  H->>D: grava na inbox (unique account_ref + event_id)
  H-->>S: 200 (ou 503 se não gravou → Asaas reenvia)
  loop a cada 60 s
    K->>I: processar inbox (segredo interno)
  end
  I->>D: concilia pagamento × parcela (valor e referência)
  I->>D: pagamento confirmado → período coberto → entitlement de PA
  I->>D: estado financeiro: PAGANTE
  I->>L: tag/plano e status ativo da vida (titular e dependentes)
  L-->>I: recibo (hash guardado)
```

| Evento Asaas                                                                        | Efeito                                         |
| ----------------------------------------------------------------------------------- | ---------------------------------------------- |
| `PAYMENT_CONFIRMED`, `PAYMENT_RECEIVED`                                             | Baixa da parcela; ativa ou mantém PAGANTE      |
| `PAYMENT_OVERDUE`                                                                   | Restringe o plano (ver 4.7)                    |
| `PAYMENT_DELETED`                                                                   | Cobrança cancelada                             |
| `PAYMENT_REFUNDED`, `PAYMENT_PARTIALLY_REFUNDED`, `PAYMENT_RECEIVED_IN_CASH_UNDONE` | Estorno: vai para revisão humana               |
| Qualquer outro                                                                      | Registrado, sem efeito (`IGNORED_UNSUPPORTED`) |

Fonte: `supabase/functions/_shared/asaas-webhook-handler.ts`, `docs/empresa/integracoes.md`. Nada é ativado na LSX antes do pagamento confirmado.
Dependentes só se vinculam depois do primeiro pagamento confirmado (`private.eva_patient_plan_contract_received`).

## 4.5 Consulta por vídeo (pronto atendimento)

```mermaid
sequenceDiagram
  autonumber
  actor P as Paciente
  participant W as Portal
  participant E as Edge: eva-clinic-emergency-session
  participant D as Postgres
  participant L as LSX
  P->>W: "Iniciar atendimento"
  W->>E: pedido (JWT do paciente, idempotency_key)
  E->>D: confere entitlement vigente (PAGANTE ou degustação)
  E->>L: provisiona/atualiza paciente se preciso
  E->>L: create-emergency-consultation
  L-->>E: código da consulta + link de uso único
  E->>E: valida que o link é do domínio aprovado da LSX
  E->>D: registra sessão
  E-->>W: sessionUrl
  W->>L: redireciona o navegador para a sala de vídeo
  L-->>E: webhook "consulta concluída" (HMAC) → recibo com hash
```

- Vídeo, áudio e prontuário acontecem **na LSX** (`portal.mobimedical.com.br`); o portal não usa câmera/microfone
  (`Permissions-Policy: camera=(), microphone=()` no host do paciente).
- Validação do link: `supabase/functions/eva-clinic-emergency-session/index.ts:126-136`. Redirecionamento: `src/pages/ClientHealthPortalPage.tsx:319`.
- Também é possível receber o link pelo WhatsApp, após verificação de identidade na conversa
  (`supabase/functions/_shared/clinic-whatsapp-video-session.ts`, flag `EVA_CLINIC_WHATSAPP_VIDEO_PROVIDER_EFFECTS_ENABLED`).

## 4.6 Cancelamento

```mermaid
sequenceDiagram
  autonumber
  actor P as Paciente
  participant B as BFF
  participant D as Postgres
  participant I as Worker de contrato
  participant S as Asaas
  participant L as LSX
  P->>B: pede cotação de cancelamento
  B->>D: eva_finance_contract_fidelity_quote → valores + quote_sha256
  P->>B: confirma (envia quote_sha256)
  B->>D: eva_patient_plan_cancel recalcula e só aceita se o hash bater
  D->>D: grava cancelamento (data de acesso final, IP em hash)
  I->>S: cancela a assinatura (até 10 tentativas, depois pendência humana)
  I->>L: ao fim do acesso, inativa as vidas
```

- O acesso continua até o fim do período já pago; desistência dentro do prazo legal de arrependimento encerra o acesso na hora
  (flag `eva.patient_plan_withdrawal_period`, ligada).
- Pagamento que chega depois do cancelamento não reativa; vira pendência de reembolso.
- Tabelas: `private.eva_finance_contract_cancellations`, `private.eva_finance_contract_provider_cancels`.

## 4.7 Suspensão por falta de pagamento

```mermaid
stateDiagram-v2
  [*] --> TESTE: degustação
  [*] --> PENDENTE: contrato criado
  PENDENTE --> PAGANTE: pagamento confirmado
  TESTE --> PAGANTE: contrata e paga
  PAGANTE --> ATRASADO: vencido sem pagamento (OVERDUE)
  ATRASADO --> PAGANTE: pagamento confirmado
  ATRASADO --> SUSPENSO: fim da cobertura paga
  SUSPENSO --> PAGANTE: pagamento confirmado
  PAGANTE --> CANCELADO: cancelamento
  SUSPENSO --> CANCELADO: cancelamento
  CANCELADO --> [*]
```

- A cobertura vai até o último dia pago (fuso de São Paulo). Sem pagamento, o pronto atendimento é bloqueado e a vida é
  suspensa/inativada na LSX.
- `EVA_CLINIC_SUSPENSION_MODE` define o comportamento na LSX: `provider_toggle` (inativa automaticamente) ou
  `manual_review` (gera pendência para a equipe). Se a LSX recusar (HTTP 403), o caso vira pendência de revisão humana
  (`supabase/functions/_shared/clinic-financial-plan-sync.ts`).
- Gates: `EVA_CLINIC_FINANCIAL_SYNC_ENABLED`, `EVA_CLINIC_REAL_EFFECTS=1`, `EVA_CLINIC_FINANCIAL_SYNC_AUTHORIZATION`.
- Runbook operacional: `docs/operations/eva-asaas-lsx-suspension-20261016.md`.

## 4.8 Dependentes

- Plano familiar com vagas numeradas (`private.eva_patient_plan_slots`), CPF do dependente guardado só em hash (`cpf_sha256`).
- O dependente cria a própria conta (mesmo fluxo 4.1) e é vinculado à vaga no primeiro acesso, se o CPF bater e o contrato estiver pago.
- Remoção de dependente: registrada em `private.eva_patient_plan_dependent_removals`; inativa a vida na LSX pela mesma reconciliação.
  Liberada por flag `eva.patient_plan_dependent_remove` (desligada por padrão).
