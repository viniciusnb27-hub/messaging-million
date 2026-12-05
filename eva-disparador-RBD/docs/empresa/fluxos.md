# Fluxos ponta a ponta

[← Índice](README.md) · Anterior: [Comissões e franquia](comissoes-e-franquia.md) · Próximo: [Operação diária](operacao-diaria.md)

Os diagramas estão em Mermaid. No GitHub eles aparecem desenhados; dentro do CRM aparecem como texto, com o mesmo conteúdo.

## 1. Venda pela Eva (pessoa física e empresa de 1 a 4 vidas)

```mermaid
flowchart TD
  A[Lead chega: campanha WhatsApp, formulário, indicação] --> B[Eva IA conversa no WhatsApp]
  B --> C{Consegue fechar?}
  C -- "sim (PF ou empresa 1 a 4 vidas)" --> D[Eva conduz no chat: cadastro, PIN e PIX; o portal paciente.yattatecnologia.com é alternativa]
  C -- "não (5+ vidas, pede pessoa, impasse)" --> H[Transfere para a franquia em rodízio - ver fluxo 2]
  D --> E[Cliente se cadastra ou entra: CPF + código WhatsApp, cria PIN]
  E --> F[Aceita Termos de Uso v1 e Política de Privacidade v2]
  F --> G[Escolhe o plano e paga por PIX na aba Financeiro]
  G --> I[Asaas confirma o pagamento via webhook]
  I --> J[Eva marca PAGANTE e inicia a fidelidade de 12 meses]
  J --> K[Eva ativa o paciente na LSX]
  K --> L[Cliente usa o PA por vídeo e inclui dependentes]
  L --> M[Cobrança mensal recorrente no Asaas]
  M --> N{Pagou?}
  N -- sim --> L
  N -- não --> O[SUSPENSO até pagar; fidelidade continua]
```

Pontos de atenção:

- **O cliente só vê a proposta/plano se entrar com o mesmo CPF** cadastrado. CPF já usado em outra conta da Eva é a causa mais comum de "não consigo entrar" ([Operação diária](operacao-diaria.md)).
- A IA manda o PIX pelo chat, em passos fixos do sistema (`venda-autonoma.ts`, com `eva.venda_autonoma_mei` ligada); o portal é só alternativa se a pessoa preferir. Vendedor humano só pré-monta a proposta, sem link (D33).
- Nada ativa na LSX antes do pagamento confirmado.

## 2. Venda por pessoa (franquia) e B2B pós-pago

```mermaid
flowchart TD
  A[Eva não fecha: 5+ vidas, pede pessoa ou impasse] --> B[Rodízio: franquia liberada > vendedor ativo e disponível]
  B --> C[Vendedor vê o lead em Meu Dia e lê a conversa da Eva]
  C --> D[Vendedor responde pelo Inbox e coleta CNPJ, razão social e CPF do responsável]
  D --> E[Monta a proposta no lead: aba Venda > Proposta; sistema calcula o preço]
  E --> F[Envia a proposta: libera no portal, vale 7 dias]
  F --> G[Responsável entra no portal com o CPF e aceita os Termos]
  G --> H{Quantas vidas?}
  H -- "1 a 4 (PIX)" --> I[Aceita a proposta e paga por PIX]
  H -- "5 ou mais (pós-pago)" --> J[Aceite de faturamento único no portal]
  I --> K[Pagamento confirmado: contrato ativo, fidelidade começa]
  J --> L[Contrato ativo; 1ª fatura proporcional emitida, vence no 5º dia útil do mês seguinte]
  L --> M[Responsável cadastra as vidas, CPF a CPF]
  M --> N[Cada vida ativa na LSX ao entrar no portal]
  K --> O[Comissão do vendedor começa a contar]
  L --> P[Comissão conta quando a 1ª fatura for paga]
  N --> Q[Todo mês: fatura no 5º dia útil; atraso = vidas INADIMPLENTE por 10 dias de carência, depois SUSPENSO]
```

Estados da proposta em **Minhas vendas**: Rascunho → Enviada (aguardando o cliente) → Aceita (aguardando PIX ou aguardando aceite da fatura) → Paga / ativa. Também: Vencida (7 dias) e Cancelada.

## 3. Pagamento: Asaas → Eva → LSX

```mermaid
sequenceDiagram
  participant P as Portal do paciente
  participant E as Eva (BFF + banco)
  participant A as Asaas
  participant L as LSX
  P->>E: cliente aceita e pede o PIX
  E->>A: cria cobrança (cliente = CPF ou CNPJ)
  A-->>P: QR Code / copia e cola
  A->>E: webhook "pagamento confirmado" (asaas-webhook)
  E->>E: asaas-payment-inbox-worker concilia pagamento x parcela
  E->>E: contrato ativo, fidelidade, PAGANTE
  E->>L: ativa o paciente (eva-finance-mobimedical-billing / sync clínico)
  L-->>P: PA por vídeo disponível
```

- O webhook do Asaas chega na Edge Function `asaas-webhook`; a conciliação é feita pelo `asaas-payment-inbox-worker`.
- Se a LSX não deixar a Eva suspender/inativar um paciente (erro 403), a conciliação fica **UNKNOWN** e aparece como pendência em `eva_data_quality_issues` para revisão humana.

## 4. Cancelamento

```mermaid
flowchart TD
  A[Cliente pede cancelamento] --> B{Pelo portal ou pela equipe?}
  B -- portal --> C[Portal calcula a multa: 30% x mensal x meses restantes]
  C --> D[Mostra o valor; cliente confirma]
  D --> E[Contrato CANCELADO; multa vira PIX com 5 dias úteis]
  B -- equipe --> F[Financeiro confere fidelidade, 7 dias e ciclo pago]
  F --> E
  E --> G[Plano individual: portal mantém o acesso até o fim do ciclo pago, Diretoria pode cortar na hora; pós-pago de empresa: vidas até o fim do mês faturado]
  G --> H[Financeiro cancela a assinatura no Asaas - manual enquanto não há integração]
  H --> I[Eva inativa o paciente na LSX: CANCELADO é inativo]
  E --> J[Comissão: parcelas futuras do vendedor canceladas se dentro de 3 meses]
```

Veja as regras em [Regras comerciais](regras-comerciais.md).

## 5. Lead, campanha e handoff (visão do WhatsApp)

```mermaid
flowchart LR
  Cofre[(Cofre: banco de leads)] --> Seg[Segmento aprovado]
  Seg --> Camp[Campanha WhatsApp]
  Camp --> Chip[Chip em rodízio, limite diário]
  Chip --> Msg[Mensagem de prospecção com "responda SAIR"]
  Msg --> Resp{Cliente responde?}
  Resp -- "SAIR/PARAR" --> Opt[Opt-out: nunca mais recebe]
  Resp -- interesse --> IA[Agente de vendas IA responde]
  IA --> Lead[Lead no CRM com os dados coletados: PF/empresa, vidas]
  IA --> T{TRANSFER_LEAD?}
  T -- sim --> H[Conversa marcada transferida; IA para; vendedor da franquia assume no Inbox]
  T -- não --> Port[Cliente vai ao portal e paga]
```

- As campanhas e o envio proativo ficam **desligados por flag** até o dono ligar (`WHATSAPP_CAMPAIGNS_ENABLED`, `OUTBOUND_MESSAGES_ENABLED`); respostas da IA ficam ligadas (`AGENT_REPLIES_ENABLED`).
- Mensagem espontânea num chip sem agente receptivo ativo é descartada (não aparece no Inbox). Antes de divulgar um número, ligue um agente receptivo nele.

## 6. Ciclo de vida de um chip (número de WhatsApp)

```mermaid
stateDiagram-v2
  [*] --> Comprado: número Salvy ou chip físico
  Comprado --> Registrado: WhatsApp Business instalado no celular, código SMS digitado
  Registrado --> Instância: Criar nova instância UAZAPI em /devices (vinculada à MobiMedical)
  Instância --> Conectado: QR Code ou código de pareamento; webhook configurado
  Conectado --> Maturação: dias 1 a 3, fora de campanha
  Maturação --> Rampa: limite diário 20 > 50 > 80 > 120 (nunca 200)
  Rampa --> Ativo: no rodízio de um agente, peso e limite diário
  Ativo --> Desconectado: celular offline ~14 dias, sessão derrubada, banimento
  Desconectado --> Conectado: reconectar por QR
  Ativo --> Draining: tirado do rodízio, termina conversas abertas
  Draining --> Bloqueado: número suspenso/banido
  Bloqueado --> [*]
```

Passo a passo de chip caído e da rampa em [Operação diária](operacao-diaria.md).

## 7. Onboarding de um vendedor ou de uma franquia

```mermaid
flowchart TD
  A[Dono cria o usuário em Usuários: papel Vendedor, empresa MobiMedical] --> B{É franquia nova?}
  B -- sim --> C[Gestão > Revendas > Nova revenda: cria unidade, time e fila]
  C --> D[Adicionar vendedor à revenda como CLT ou MEI]
  B -- não --> D
  D --> E[Franqueada em /franquia > Equipe: ativa, define meta do CLT]
  E --> F[Academy: treinamento Guia do Vendedor e Roteiro]
  F --> G[Gestão > Revendas > Liberar para vender]
  G --> H[Leads da Eva passam a cair no rodízio da franquia]
```
