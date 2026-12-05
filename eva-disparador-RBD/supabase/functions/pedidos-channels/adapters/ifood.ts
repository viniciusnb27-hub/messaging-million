// Adaptador iFood: PARADO DE PROPÓSITO.
//
// developer.ifood.com.br responde 403 com verificação anti-bot, e a busca web trouxe só
// trechos. Faltam, sem confirmação na página oficial: caminho de polling e de ack (há três
// versões nos trechos), estrutura completa do pedido, valores em dinheiro, caminho do
// telefone e do localizador, algoritmo da assinatura do webhook e endpoints de status da
// loja. A lista completa, com fonte, está em docs/mobipedidos/ifood-homologacao.md.
//
// Regra: nenhum endpoint ou campo é inventado. Quando a documentação for lida, este
// arquivo implementa ChannelAdapter (ports.ts) e entra no mapa de adaptadores de index.ts.
// Credencial do app é global: secret da edge ou Vault, nunca tabela.
export const IFOOD_ADAPTER_READY = false;
