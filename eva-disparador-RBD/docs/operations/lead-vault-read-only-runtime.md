# Lead Vault — integração read-only do Intelligence Node

Estado padrão: desligado. A interface continua no `DEMO` e a rota retorna
`503 lead_data_not_enabled` enquanto as flags não forem ativadas numa janela
autorizada.

Para habilitar uma avaliação controlada, os dois planos precisam de opt-in
independente, além de contexto tenant/C-Level e configuração S2S válida:

- browser: `VITE_LEAD_VAULT_DATA_MODE=NODE_PRIMARY` e
  `VITE_LEAD_VAULT_READ_ONLY_ENABLED=true`;
- servidor: `LEAD_DATA_SOURCE_MODE=NODE_PRIMARY` e
  `LEAD_DATA_NODE_READ_ONLY_ENABLED=true`;
- transporte: URL privada em `LEAD_DATA_NODE_ALLOWED_HOSTS`, credencial S2S e
  configuração Supabase válidas.

Não registrar valores de URL privada, chaves ou dados de leads neste repositório.
O protocolo envia `externalEffects=false`, usa HMAC e aceita apenas operações
read-only allowlisted. Campanhas, persistência de segmentos, provider, Finance,
Auth, Voice e Academy permanecem fora deste contrato.
