# Modelo de domínio

## Agregados

### Household

Representa a família. Pessoas podem entrar ou sair da família sem duplicar o cadastro.

### Product / ProductVersion

Existem apenas dois códigos de produto: `FUNERAL` e `TELEMEDICINE`. Condições históricas ficam em versões.

### Offer

Uma oferta referencia uma ou duas versões de produto. `COMBO` é uma composição, não um terceiro produto.

### Order

Congela vendedor, origem, preços e itens comercializados.

### Contract

Congela textos, coberturas, pessoas, preços e evidências.

### Subscription

Controla vigência e elegibilidade de cada produto independentemente.

### Invoice / Charge

`Invoice` é a obrigação interna. `Charge` é a tentativa externa na Paglog.

### SplitAllocation

Registra o split esperado e o split confirmado. Nunca recalcula silenciosamente cobranças antigas.

### CommissionEntry

Registra a obrigação com o vendedor. Reembolsos criam reversões.

## Invariantes

- uma pessoa não deve ser duplicada dentro da organização;
- preço assinado não muda retroativamente;
- assinatura e pagamento são estados diferentes;
- telemedicina só ativa após provisioning;
- split soma exatamente o total da cobrança;
- comissão não nasce de mero cadastro;
- evento duplicado não produz efeito duplicado.
