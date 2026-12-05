# Vertical Celomar — Patrimônio e Recebíveis

## Volume inicial estimado

- aproximadamente 150 veículos vendidos parcelados;
- aproximadamente 40 imóveis locados;
- aproximadamente 30 veículos locados para motoristas de aplicativo.

Esse volume é pequeno para Postgres/Supabase e deve operar no mesmo monólito modular, com isolamento por tenant.

## Domínios

### Clientes e empresas

O cadastro universal `counterparties` representa CPF ou CNPJ e pode ser comprador, locatário, condutor, fiador ou responsável financeiro.

### Patrimônio

`business_assets` representa o bem. Os detalhes ficam em `vehicles` ou `properties`.

Estados típicos:

- disponível;
- reservado;
- vendido;
- locado;
- alugado;
- manutenção;
- inativo.

### Venda de veículos

Suporta:

- à vista;
- entrada;
- saldo parcelado;
- cronograma exato em centavos;
- vencimento;
- juros e multa configuráveis;
- transferência;
- veículo usado como entrada;
- contrato e assinatura;
- recebíveis e baixa.

### Locação de imóveis

Suporta:

- aluguel mensal;
- caução/garantia;
- vigência;
- reajuste;
- vencimento;
- vistoria;
- despesas;
- inadimplência;
- renovação e encerramento.

### Locação de veículos

Suporta:

- frequência diária, semanal ou mensal;
- motorista;
- plataforma de aplicativo;
- caução;
- quilometragem;
- limite e excedente;
- manutenção;
- seguro;
- multas;
- vistoria, entrega e devolução.

### Recebíveis

Cada contrato possui um plano e parcelas. A segunda via usa o mesmo cálculo do backoffice e guarda o snapshot usado na emissão.

## Regras não preenchidas por suposição

Produção permanece bloqueada até serem aprovados:

- multa;
- juros;
- correção;
- desconto antecipado;
- política de atraso;
- contrato de venda;
- contratos de locação;
- cobrança Paglog;
- comissão;
- migração dos contratos atuais.
