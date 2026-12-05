# GestorFlow — decisões do dono

Lista única do que só o dono resolve. Vale para o Celomar e para qualquer cliente novo.
Marque `[x]` e preencha a data quando resolver. Sem a decisão, o item fica como está e o cliente
não liga. Atualizado em 03/11/2026.

Origem: `products/super-gestor/docs/30_CELOMAR_PENDENCIAS.md` e
`supabase/migrations/20261023153000_gestor_clientes_celomar_luto.sql` (campo `pendingDecisions`).

## A. Por cliente (repetir para cada cliente novo)

| Feito | Decisão                                                                                | Quem informa | Resposta / data                                     |
| ----- | -------------------------------------------------------------------------------------- | ------------ | --------------------------------------------------- |
| [ ]   | Razão social                                                                           | Cliente      |                                                     |
| [ ]   | CNPJ                                                                                   | Cliente      |                                                     |
| [ ]   | E-mail e telefone de suporte e de cobrança                                             | Cliente      |                                                     |
| [ ]   | Endereço e WhatsApp (no Celomar, também `apps/site/config.js`)                         | Cliente      |                                                     |
| [ ]   | E-mail do dono do cliente (recebe o convite OWNER)                                     | Cliente      |                                                     |
| [ ]   | Domínio do sistema (Celomar: `gestao.celomarautomoveis.com`) e acesso ao DNS           | Cliente      |                                                     |
| [ ]   | Planilhas reais nos modelos de `templates/imports/celomar` (ou do vertical do cliente) | Cliente      |                                                     |
| [ ]   | Conta Asaas de produção no CNPJ do cliente (chave de API e token do webhook)           | Cliente      |                                                     |
| [x]   | Segunda via pública com código por WhatsApp ou e-mail: pode ligar?                     | Dono         | Pode ligar, com código só por WhatsApp (03/11/2026) |

## B. Taxas (Celomar: sugestões a aprovar)

| Feito | Taxa                  | Sugestão   | Aprovado                |
| ----- | --------------------- | ---------- | ----------------------- |
| [x]   | Juros do parcelamento | 1,99% a.m. | 1,99% a.m. (03/11/2026) |
| [x]   | Multa por atraso      | 2%         | 2% (03/11/2026)         |
| [x]   | Mora                  | 1% a.m.    | 1% a.m. (03/11/2026)    |

Cliente novo: o dono define as taxas dele. Elas valem por cobrança, não por sistema.

## C. Jurídico

| Feito | Decisão                                                                       | Resposta / data |
| ----- | ----------------------------------------------------------------------------- | --------------- |
| [ ]   | Minuta de compra e venda parcelada (inclusive vencimento antecipado) revisada |                 |
| [ ]   | Minuta de locação para motorista de aplicativo revisada                       |                 |
| [ ]   | Contrato Yatta–cliente (SaaS): modelo único e quem assina pela Yatta          |                 |
| [ ]   | Termos de uso e política de privacidade do sistema do cliente                 |                 |

## D. Comercial e cobrança do SaaS

| Feito | Decisão                                                                                                                | Resposta / data                                                               |
| ----- | ---------------------------------------------------------------------------------------------------------------------- | ----------------------------------------------------------------------------- |
| [ ]   | Preço do SaaS (mensalidade, setup, faixa por volume)                                                                   | Sem decisão em 03/11/2026                                                     |
| [ ]   | Conta Asaas de produção da Yatta para cobrar o SaaS de cada cliente (a Paglog foi trocada pelo Asaas, por organização) |                                                                               |
| [ ]   | Fornecedor de assinatura eletrônica (hoje em `FAKE` e desligada)                                                       | Sem decisão em 03/11/2026                                                     |
| [x]   | Quando começar a cobrar o Celomar: no ar, após 30 dias ou após a migração de dados                                     | Celomar fica grátis por enquanto, sem data de início de cobrança (03/11/2026) |

## E. Autorizações de liga/desliga (regra de produção)

Nada abaixo é feito sem o dono pedir. CI verde não autoriza.

| Feito | Autorização                                                                                                        | Data |
| ----- | ------------------------------------------------------------------------------------------------------------------ | ---- |
| [ ]   | Ligar a instância (`enabled = true` em `private.eva_product_tenants`) e o produto (`private.eva_product_switches`) |      |
| [ ]   | Trocar Asaas de SANDBOX para produção                                                                              |      |
| [ ]   | Ligar as rotinas (`gestor.scheduled_jobs`)                                                                         |      |
| [ ]   | Ligar WhatsApp, e-mail e régua de cobrança do cliente                                                              |      |
| [ ]   | Descongelar o produto: o README de `products/super-gestor` ainda traz o aviso de congelamento de 29/10             |      |
