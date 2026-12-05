# Nota fiscal de serviço (NFS-e) direto no Emissor Nacional

Estado: pronta e **desligada**. A Eva emite a NFS-e das empresas do grupo direto na API da Receita (Sefin Nacional / ADN), sem intermediária e sem custo por nota. Curitiba usa o Emissor Nacional desde 01/01/2026. Nada é emitido até o dono subir o certificado, preencher a configuração fiscal e ligar as duas chaves abaixo.

As regras de quem recebe nota, estorno e DRE são as mesmas da BrasilNFe (`docs/operations/nfse-brasilnfe.md`). O provedor é escolhido **por empresa** na configuração fiscal; a BrasilNFe continua o padrão.

## O que falta do dono (só isto)

1. **Certificado A1** (`.pfx` e senha) de cada CNPJ que vai emitir. Começar pela MobiMedical.
2. Do **contador**, para cada CNPJ:
   - Código de tributação nacional (6 números) do serviço.
   - NBS (9 números), se o contador indicar.
   - Alíquota de ISS (%), regime tributário e retenções.
   - Inscrição municipal.

## Ordem para ligar (uma coisa por vez)

1. Trem publicado (migration `20261113500000_eva_nfse_emissor_nacional.sql`). Nada muda: tudo nasce desligado.
2. Tela **Financeiro, Notas fiscais** (`/financeiro/notas-fiscais`), na **Configuração fiscal** da empresa:
   - Provedor: **Emissor Nacional**.
   - Ambiente: **Homologação** (produção restrita, sem valor fiscal).
   - Série: só números (ex.: `1`).
   - CNPJ, inscrição municipal, município IBGE (`4106902` para Curitiba), alíquota, regime, código de tributação nacional, NBS e a data de início (hoje).
3. Na mesma tela, bloco **Certificado A1**: enviar o `.pfx` e a senha. Eles vão só para o Supabase Vault; a tela nunca mostra nem guarda o arquivo. Depois do primeiro ciclo do serviço, a tela mostra o titular e a validade.
4. Na VPS (dona do deploy, quando o dono pedir):
   - Em `/opt/eva/config/queue-worker.env`: `EVA_NFSE_DIRECT_ENABLED=true` (modelo em `deploy/env/queue-worker.env.example`).
   - Instalar o serviço `deploy/systemd/eva-nfse-direct.service.template` como `/etc/systemd/system/eva-nfse-direct.service`, depois `systemctl daemon-reload` e `systemctl enable --now eva-nfse-direct`.
   - O serviço roda com usuário dinâmico (sem sudo, sem escrita no disco): `/opt/eva/app` precisa ser legível por todos (o `queue-worker.env` é lido pelo systemd como root).
   - Log: `journalctl -u eva-nfse-direct -f`. Procure `eva_nfse_direct_started` com `enabled: true`.
5. Ligar a flag da empresa (MobiMedical `8669ed16-61bf-41e1-a95a-35d27ea2972e`):

```sql
begin;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
select public.eva_admin_set_feature_flag('8669ed16-61bf-41e1-a95a-35d27ea2972e', 'eva.nfse_emission', true, null, null, null, 'ligar NFS-e Emissor Nacional em homologação');
commit;
```

6. Teste em homologação: um pagamento de teste confirmado de cliente pagante. Em até 5 minutos a nota aparece **Emitida**, com número, chave de acesso (50 caracteres) e PDF (DANFSe). Depois, estornar o pagamento e conferir que a nota fica **Cancelada**.
7. Só depois de o contador conferir a nota de teste: trocar o ambiente para **Produção**.

Para desligar: a flag com `false` (vale na hora) ou `EVA_NFSE_DIRECT_ENABLED=false` e `systemctl restart eva-nfse-direct`. A fila fica parada; nada se perde.

## Como funciona

- Serviço Bun `workers/eva-queue/src/nfse-direct-main.ts`, um ciclo a cada 5 minutos (`EVA_NFSE_DIRECT_INTERVAL_MS`).
- A cada ciclo: enfileira os pagamentos (`eva_nfse_sweep`), pega as notas do Emissor Nacional (`eva_nfse_claim(..., 'EMISSOR_NACIONAL')`), lê o certificado do Vault só em memória, assina a DPS e envia com mTLS (`fetch` do Bun com o certificado).
- XML e assinatura: biblioteca `open-nfse@0.11.1` (MIT), só as funções puras.
- O id da DPS é gravado na nota **antes** do envio. Se a resposta não chega, a fila consulta por esse id antes de emitir de novo, para não duplicar.
- Com nota pendente, em consulta ou em cancelamento, a Eva recusa trocar provedor, CNPJ ou município da empresa.
- Certificado inválido, vencido ou com senha errada: a nota volta para a fila com o motivo na tela, sem chamar a Receita.
- Apagar o certificado ou a empresa apaga os segredos do Vault.

## Conferir

```sql
select status, phase, attempts, reason_code, reason_message, chave_acesso, dps_id, next_attempt_at
  from public.eva_nfse_invoices where provider = 'EMISSOR_NACIONAL' order by created_at desc limit 20;
```

## Pontos a confirmar em homologação

Nenhuma chamada real à Receita foi feita ainda. Confirmar no primeiro teste: aceite da DPS com os códigos do contador, consulta pelo id da DPS, cancelamento (evento 101101) e o DANFSe gerado.

## Peças

- Banco: `supabase/migrations/20261113500000_eva_nfse_emissor_nacional.sql`; teste `supabase/tests/database/eva_nfse_emissor_nacional.test.sql`.
- Provedor: `workers/eva-queue/src/nfse/emissor-nacional-provider.ts`; ciclo `workers/eva-queue/src/nfse-direct-runner.ts`; entrada `workers/eva-queue/src/nfse-direct-main.ts`.
- Serviço: `deploy/systemd/eva-nfse-direct.service.template`; env `deploy/env/queue-worker.env.example`.
- Tela: `src/pages/v11/NfseV11Page.tsx`.
