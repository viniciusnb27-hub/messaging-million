# Edge Functions do Yatta Super Gestor

## Públicas

- `public-onboarding`: entrada controlada de novos clientes;
- `public-payment-portal`: CPF/CNPJ → OTP → recebíveis → Pix/boleto;
- `eva-sales-intent`: recebe intenção comercial assinada da EVA;
- `paglog-webhook`: valida e persiste eventos financeiros;
- `asaas-webhook`: valida o token do Asaas e grava o evento na inbox;
- `signature-webhook`: valida e persiste eventos de assinatura;
- `mobimedical-webhook`: valida e persiste eventos de elegibilidade;
- `health`: saúde das integrações;
- `public-showcase`: vitrine do site do lojista (`GET ?tenant=<slug>`). Lista só veículos DISPONIVEL com preço anunciado (função SQL `public_vehicle_showcase`, executável só pelo service_role), com URL assinada de 1 hora da foto de capa, `Cache-Control` de 2 minutos e CORS só para `https://celomarautomoveis.com`, `https://www.celomarautomoveis.com` e localhost. Nunca devolve placa, Renavam, chassi, custos, margem, preço mínimo, reserva ou dado de cliente.

## Autenticadas

- `asset-operations`: clientes, veículos, imóveis, vendas, locações, despesas e recebíveis;
- `receivable-operations`: cobrança avulsa, quitação antecipada (simulação, efetivação e cancelamento) e renegociação;
- `vehicle-inventory`: estoque de veículos (preço, reserva, fotos);
- `celomar-import`: importação de clientes, veículos e contratos do Celomar;
- `rental-operations`: operação da locação semanal (entrega, vistorias, caução, multas, devolução); `run-schedule` é chamado pelo agendador com o segredo interno;
- `contract-data`: dados completos (decifrados no servidor) do contrato de veículo para a minuta, com auditoria do acesso;
- `staff-invite`: acessos da equipe (listar, convidar com papel e e-mail do Auth, trocar papel, desligar e religar); só admin.full;
- `yatta-control-plane`: operações administrativas da plataforma Yatta.

## Internas

- `integration-worker`: processa a inbox, incluindo pagamentos universais e legados;
- `outbox-worker`: entrega EVA, notificações, segunda via Paglog/Asaas e cancelamento no Asaas da caução cancelada;
- `scheduled-jobs-worker`: jobs agendados (recebíveis, régua de cobrança, reservas de estoque vencidas);
- `notification-worker`: renderiza templates e entrega OTP/comunicações;
- `workflow-worker`: executa ações declarativas com retry e auditoria.

## Regra de webhook

1. validar assinatura e proteção contra replay;
2. validar tamanho e formato;
3. persistir payload bruto com event ID único;
4. responder rapidamente;
5. processar assíncrono;
6. aplicar backoff;
7. mover para DLQ após limite;
8. permitir reprocessamento auditado.

## Segunda via universal

A função pública atende:

- mensalidades de planos;
- telemedicina;
- venda parcelada de veículos;
- aluguel de imóveis;
- aluguel de veículos;
- recebíveis manuais ou migrados.

Nenhum recebível é exibido antes do OTP. CPF/CNPJ são pesquisados por hash; destinos, OTPs e códigos de pagamento ficam cifrados.

## Providers reais

Não substituir fakes sem documentação oficial, sandbox, testes contratuais e reconciliação.
