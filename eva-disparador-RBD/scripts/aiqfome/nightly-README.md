# Atualização noturna Aiqfome — pacote local desativado

Este pacote prepara um processo independente entre 00:00 e 06:00 em
`America/Sao_Paulo`. Nenhum timer foi instalado, nenhuma coleta foi iniciada e
nenhuma credencial foi configurada. `nightly-policy.example.json` documenta as
constantes do código; não é uma configuração capaz de ampliar os limites.

A autoridade da fila é `nightly.sqlite3`, em um diretório novo. O programa rejeita
diretórios com `jobs.sqlite3` ou `identity.json` dos coletores antigos. A CLI
inicia em escopo de canário: duas cidades e até vinte lojas por cidade. Esse
escopo fica registrado no SQLite e não pode abrir uma fila ampla por engano.
O limite também é cumulativo no estado: no canário o banco rejeita a terceira
cidade e a 21ª loja de cada cidade em execuções futuras. Um estado canário que
já exceda esses limites falha fechado e não continua a coleta.
`--full-catalog` promove explicitamente o estado; uma coleta ampla também exige
`AIQFOME_NIGHTLY_FULL_SCOPE_ACK=FULL_PUBLIC_CATALOG_APPROVED`. O canário começa
em estado novo e não aceita seed. `init --full-catalog --seed <export.jsonl>`
lê somente um export imutável das URLs conhecidas, sem abrir filas ou snapshots
dos coletores antigos. Rodar `status` não acessa rede.

## Política e capacidade

Uma trava de processo cobre coleta e entrega. Todas as tentativas HTTP, incluindo
diretório, cidades, lojas, retries e entrega de observações à EVA, compartilham
intervalo mínimo de cinco segundos e orçamento persistido de 3.600 por noite.
O limite inclui reservas perdidas por crash, de modo conservador. Reiniciar o
processo não zera orçamento, cooldown, tentativas ou próxima reserva.

O diretório recebe prioridade máxima. Cidades novas vêm em seguida. Lojas novas
precedem a atualização de cidades já conhecidas; uma em cada cinco reservas
prioriza estas cidades para que a descoberta continue avançando. A atualização
das lojas conhecidas usa a data de observação mais antiga. A fila inteira
pendente permanece entre ciclos, sem duplicar recursos ativos. Lojas conhecidas
continuam elegíveis mesmo se não reaparecerem na página de cidade naquela noite.

21.856 páginas de loja exigiriam pelo menos 30h21min20s com cinco segundos entre
requisições, antes da descoberta e das entregas à EVA. O objetivo diário é
descobrir novidades e avançar a atualização incremental; não prometer varredura
integral diária. Cada loja concluída gera uma entrega adicional ao backend.

O worker reserva timeout e margem antes de requisitar: 45 segundos para fonte,
15 para a ponte e cinco para encerramento. Usa limite de relógio local e monotônico,
timeout de subprocesso e `STOP` local. Após 06:00 não começa coleta nem entrega;
o template de serviço tem também limite externo de seis horas. Persistência e
finalização local de recibos podem ocorrer ao encerrar um processo interrompido.

404/410 ficam indisponíveis sem retry cego no próximo dia. 401/403 abrem circuito
persistente. 429 preserva o cooldown global de pelo menos 120 segundos ou o
`Retry-After` maior. Falhas transitórias têm no máximo três tentativas por trabalho;
esgotamento abre circuito para revisão. Não há comando de desbloqueio automático.
`CLOSED` é disponibilidade observada, nunca encerramento definitivo. Status
numérico sem semântica comprovada produz `UNKNOWN`.

## Persistência e integração

Snapshots são imutáveis por recibo/tentativa, comprimidos e versionados. A conclusão
grava recibo, fila de filhos e outbox na mesma transação SQLite. Um lease recupera
trabalho interrompido, com token para rejeitar conclusão de execução antiga.

`run` exige simultaneamente a trava/ACK da fonte e a trava/ACK da ponte da EVA;
uma execução de fonte sem ponte não é aceita. O template de serviço passa
`--canary`, então cada canário visita no máximo o diretório, duas páginas de
cidade e vinte páginas de loja por cidade. `--full-catalog` só deve ser usado
após revisão do canário e aprovação separada do escopo completo. As entregas da
outbox são intercaladas na mesma janela, evitando acumular toda a noite antes do
envio. Um timeout de entrega preserva exatamente o mesmo payload e `receipt_id`
para tentativa posterior. Só
`{ "accepted": true, "receipt_id": "<mesmo UUID>" }` confirma recebimento.
Uma resposta 200 genérica ou ID diferente mantém a entrega pendente.

Destino de produção: `https://cuzhggjtfamlhdvbzafj.supabase.co/functions/v1/aiqfome-catalog-sync`.
O worker fixa o hostname do projeto EVA e rejeita outros hosts, portas não padrão,
credenciais, query e fragmento; HTTP em loopback fica restrito a laboratório.
Sem redirect ou proxy. O segredo `x-eva-internal-secret` tem 32 a 4096 bytes e
não pode ter espaços nas extremidades. O corpo contém
`operation: ingest_observations`, `receipt_id`, `cycle_date` e observações mínimas
de identidade, cidade, status, horário e SHA do HTML; não transmite HTML bruto.
A URL de origem é rigorosamente `https://aiqfome.com/{UF}/{cidade}/{loja}`.
Chaves de cidade normalizam UF para minúscula para o catálogo, mantendo a UF
maiúscula da URL pública. O backend deve validar identidade e deduplicar recibos.

Opt-ins independentes (nenhum valor está configurado neste pacote):

- Fonte no canário: argumento `--enable-public-source` e
  `AIQFOME_NIGHTLY_SOURCE_ACK=PUBLIC_NIGHTLY_COLLECTION_APPROVED`.
- Ponte: argumento `--enable-bridge`,
  `AIQFOME_NIGHTLY_BRIDGE_ACK=ADDITIVE_CATALOG_DELIVERY_APPROVED`,
  `AIQFOME_NIGHTLY_BRIDGE_URL` e `AIQFOME_CATALOG_SYNC_SECRET` fora do Git.
- Catálogo completo: opção `--full-catalog` e ACK independente
  `AIQFOME_NIGHTLY_FULL_SCOPE_ACK=FULL_PUBLIC_CATALOG_APPROVED`.
- Endpoint: os gates existentes de catálogo precisam estar aprovados e ativos;
  endpoint bloqueado mantém a outbox pendente, nunca vira sucesso local.

O exemplo de variáveis é `nightly.env.example`; o destino aponta somente para a
Function da EVA. Os ACKs e segredo permanecem vazios até a aprovação. O
`package-nightly-release.sh` e o workflow manual `Package EVA Aiqfome host release`
geram um arquivo sem credenciais, sempre para o SHA integral que já está em
`origin/main`. O workflow publica também o SHA-256 do arquivo no resumo da
execução. Extraia o
artefato em um diretório root-owned fora de `/home`, por exemplo
`/var/tmp/eva-aiqfome-packages/$sha`; mantenha-o separado do diretório de
instalação `/opt/eva-aiqfome/releases/$sha`.

`nightly-host-setup.sh --preflight` só lê estado. `--apply` cria a conta de
sistema, copia o exemplo de ambiente apenas se ainda não existir, renderiza e
verifica as units, instala-as e executa `systemctl daemon-reload`. Ele
**não habilita nem inicia** o serviço ou timer. Uso no host escolhido, depois
de baixar e validar o SHA-256 do artefato. A instalação é inicial para um SHA e
units ainda ausentes; erro durante `--apply` remove os recursos que o script
criou. Para uma versão já instalada, não sobrescreva o diretório imutável:
prepare um novo fluxo de atualização revisado.

```bash
sha=<SHA-integral-de-40-caracteres>
archive="eva-aiqfome-worker-$sha.tar.gz"
cd /var/tmp
sha256sum --check SHA256SUMS
actual_archive_sha256="$(sha256sum "$archive" | cut -d ' ' -f 1)"
test "$actual_archive_sha256" = '<Archive-SHA-256-do-resumo-do-workflow>'
package_root="/var/tmp/eva-aiqfome-packages/$sha"
sudo install -d -o root -g root -m 0755 "$package_root"
sudo tar --no-same-owner -xzf "$archive" -C "$package_root"
sudo chown -R root:root "$package_root"
sudo chmod -R go-w "$package_root"
sudo bash "$package_root/scripts/aiqfome/nightly-host-setup.sh" --preflight \
  --source-root "$package_root" --expected-sha "$sha"
sudo bash "$package_root/scripts/aiqfome/nightly-host-setup.sh" --apply \
  --source-root "$package_root" --expected-sha "$sha"
```

O `--apply` deixa `/etc/eva/aiqfome-nightly.env` como `root:eva-aiqfome`, modo
`0640`. Depois da aprovação, preencher no host o ACK da fonte, o ACK da ponte e
o mesmo segredo hexadecimal de 64 caracteres guardado como secret do ambiente
`production` do GitHub Actions. Manter
`AIQFOME_NIGHTLY_FULL_SCOPE_ACK` vazio. O preflight, se repetido, informa apenas
`HOST_ENV=canary-ready` ou `HOST_ENV=gates-closed`; no estado pronto, também
imprime `AIQFOME_HOST_SECRET_SHA256`, uma impressão digital para conferir com o
secret do GitHub. O segredo em si nunca é impresso.

O procedimento completo, incluindo os campos exatos do workflow, está em
[`docs/operations/aiqfome-deployment-handoff.md`](../../docs/operations/aiqfome-deployment-handoff.md).

O unit roda como `eva-aiqfome`, grava estado apenas em `StateDirectory`, mantém
o código read-only e ativa isolamento do systemd. O runtime exige Python com
`zoneinfo` e a base de fusos, além de curl para a fonte e a ponte. Ambos têm
timeout total de subprocesso; o segredo da ponte passa apenas pelo stdin
privado, sem aparecer nos argumentos do processo.

O template usa `TimeoutStartSec=6h`, que limita a execução `Type=oneshot` conforme
a [documentação oficial do serviço systemd](https://raw.githubusercontent.com/systemd/systemd/main/man/systemd.service.xml).
`Nice=15` reduz a prioridade em contenção, conforme a
[documentação de execução](https://raw.githubusercontent.com/systemd/systemd/main/man/systemd.exec.xml).
`CPUQuota=20%` limita o tempo a 20% de um núcleo e `MemoryMax=256M` impõe um teto
de memória do processo, conforme os
[controles de recursos systemd](https://raw.githubusercontent.com/systemd/systemd/main/man/systemd.resource-control.xml).
São limites propostos para revisão no host final; exceder a memória pode encerrar
o worker, cuja fila será retomada na próxima janela. O template não altera limites
de processos existentes.

## Verificação local

```sh
python3 scripts/aiqfome/test-nightly-catalog-worker.py
```

Os testes injetam relógio e transporte falsos: janela/deadline, orçamento,
intervalo, retomada, prioridade, bloqueios, snapshot versionado, lease/fencing,
confirmação estrita e replay idempotente. O cliente real da ponte é exercitado
com subprocesso simulado, verificando timeout total, payload 0600 e ausência do
segredo nos argumentos. O parser também foi conferido, somente leitura, contra
snapshot preservado cujo SHA HTML é
`014c8a6def755220f18f4ad75a919f3880ce66186ebf341a3f3c96f66fc6e513`.
O antigo script de cidades não preservava HTML; sua estrutura `restaurantes`,
`secoes` e links canônicos é coberta por fixture sintética mínima.

## Cidades escolhidas e telefones (09/11/2026)

- `--city maringa-PR` (repetível, até 10; ou `AIQFOME_NIGHTLY_CITIES=a-PR,b-SC`) busca
  só essas cidades, direto na página da cidade, sem varrer o diretório. O teto do
  canário passa a ser "as cidades escolhidas" e `--max-stores-per-city N` (1–2000,
  padrão 20). Sem `--city` o comportamento antigo (2 cidades quaisquer) continua.
  Use um diretório de estado novo ao trocar o conjunto de cidades.
- **Curitiba não existe no Aiqfome** (conferido em 09/11/2026): a página
  `/restaurantes/curitiba-PR` responde 200 com lista vazia e a cidade não está no
  diretório (510 cidades; no PR, 192, entre elas Maringá). O worker segura essa
  cidade em revisão (`empty_or_unrecognized_city`) sem erro.
- A página pública de cada loja traz `telefones`, `celulares` e `telefones_celulares`.
  O worker normaliza para E.164 (`55` + DDD + número), marca `MOBILE` (9 dígitos
  começando em 9) ou `LANDLINE`, guarda no máximo 5, além de atividade e endereço.
  Só `MOBILE` é candidato a WhatsApp; não prova que o número tenha WhatsApp.
  CNPJ não é capturado. O destino é `private.aiqfome_catalog_store_contacts`
  (RPC `eva_aiqfome_catalog_contacts_write`, só `service_role`); importar para
  leads/campanha é outro passo, com decisão do dono (LGPD, opt-out).
- A página real mudou: `restaurantes` agora é atribuído duas vezes (idênticas; o
  parser aceita repetição idêntica) e o campo de abertura é `status` numérico (sem
  significado provado: `source_status` fica `UNKNOWN` e o valor vai em `raw_status`).
- Testes: `python3 scripts/aiqfome/test-nightly-parsers.py` (fixtures reais aparadas em
  `scripts/aiqfome/fixtures`).

## Docker sem sudo

`nightly-docker-setup.sh` é o caminho sem root (container); `nightly-host-setup.sh`
segue sendo o caminho root + systemd para host dedicado.

```bash
bash scripts/aiqfome/nightly-docker-setup.sh --preflight
bash scripts/aiqfome/nightly-docker-setup.sh --apply        # imagem + env em branco + pasta de estado
bash scripts/aiqfome/nightly-docker-setup.sh --test         # testes offline no container, sem rede
bash scripts/aiqfome/nightly-docker-setup.sh --print-run --city maringa-PR --max-stores 200
```

Para ligar (só com OK do dono): preencher `~/.eva-aiqfome/nightly.env`
(`AIQFOME_NIGHTLY_SOURCE_ACK=PUBLIC_NIGHTLY_COLLECTION_APPROVED`,
`AIQFOME_NIGHTLY_BRIDGE_ACK=ADDITIVE_CATALOG_DELIVERY_APPROVED`,
`AIQFOME_CATALOG_SYNC_SECRET` = o mesmo segredo configurado na Edge) e agendar o
comando de `--print-run` às 00:00 (America/Sao_Paulo); o worker só trabalha entre 00:00 e
06:00. No lado da EVA: `AIQFOME_CATALOG_SYNC_ENABLED=true`, `AIQFOME_CATALOG_SYNC_ACK=CLINIC_FINALIZED`,
`AIQFOME_CATALOG_SYNC_SECRET` (32+ bytes), a migration `20261115700000` aplicada e a Edge
`aiqfome-catalog-sync` reimplantada pelo workflow.

Cidades x lojas por cidade acima de 2x20 (ex. `--max-stores 200`) exigem também
`AIQFOME_NIGHTLY_FULL_SCOPE_ACK=FULL_PUBLIC_CATALOG_APPROVED` no env; sem ele o worker recusa.
