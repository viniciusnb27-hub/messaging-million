# Operação de e-mails EVA

O canal de e-mail é separado do WhatsApp. Todo envio passa por `email_delivery_outbox` e pelo worker interno; o navegador apenas cria rascunhos, importa público e solicita operações autenticadas.

## Pré-requisitos de produção

1. Criar e verificar `mail.yattatecnologia.com` no Resend.
2. Publicar os registros SPF, DKIM e DMARC indicados pelo Resend e aguardar a verificação completa.
3. Configurar, como secrets do Supabase/VPS (nunca `VITE_*`), `RESEND_API_KEY` e `RESEND_WEBHOOK_SECRET`.
4. Configurar `EVA_PUBLIC_APP_URL=https://crm.yattatecnologia.com` no ambiente das Functions.
5. Incluir somente endereços de smoke test em `EVA_EMAIL_TEST_RECIPIENTS`.
6. Criar o webhook Resend para `https://<project-ref>.supabase.co/functions/v1/resend-webhook`.
7. Validar um evento de teste assinado antes de habilitar `EMAIL_OUTBOUND_ENABLED=true` no scheduler.

Enquanto `EMAIL_OUTBOUND_ENABLED=false`, a fila e a interface continuam disponíveis, mas nenhum e-mail é enviado.

## Consentimento e segurança

- Campanhas de marketing exigem origem e data de consentimento antes de enfileirar destinatários.
- Bounce, denúncia e descadastro inserem supressão e bloqueiam novos envios automaticamente.
- O link visível de descadastro pede confirmação; o POST de um clique do provedor usa token aleatório armazenado apenas como hash.
- Timeouts ou 5xx repetem com a mesma chave de idempotência apenas dentro da janela do provedor; depois entram em `delivery_unknown` e exigem decisão explícita.
- Não habilite rastreamento de abertura ou clique sem revisão de privacidade e base legal.

## Relatórios salvos, compartilhados e agendados

- Relatórios salvos preservam somente filtros e continuam a consultar os dados com a sessão do titular.
- Compartilhamentos usam um token opaco, hash no banco e expiração máxima de 90 dias. A rota pública mostra apenas KPIs, série diária e geografia agregada; ela não contém contatos, telefones, conversas, IDs de recursos ou filtros internos.
- O agendamento semanal/diário envia apenas um resumo transacional ao e-mail autenticado do titular da conta. Ele cria uma entrada `report` na mesma outbox auditável e nunca chama o Resend diretamente.
- Antes de ativar o e-mail em produção, validar também o worker `report-delivery-worker`, um compartilhamento expirado e um resumo agendado no staging.

## Corte seguro

1. Aplicar migration e Functions primeiro em staging.
2. Criar uma campanha transacional e enviar somente a endereço autorizado.
3. Confirmar aceite, entrega e webhook duplicado no painel e no banco.
4. Testar descadastro e confirmar que nova campanha de marketing é suprimida.
5. Só então habilitar o scheduler de e-mail em produção, inicialmente com uma campanha pequena e números monitorados.
