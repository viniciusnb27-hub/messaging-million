# Retirada do VPS privado de LLM — 2026-09-30

## Decisão e escopo

O proprietário autorizou retirar as dependências do nó `vmi3529525`
(`169.58.226.161`, WireGuard `10.80.0.2`), presumindo indisponíveis os dados
que existiam exclusivamente nele. Um novo LLM será tratado depois das pendências
comerciais. Recuperação de dados e cancelamento no provedor seguem separados.

Base reconciliada: `465cdba1c11abb843401378afef559335ca7010c`, comprovada em
`main`, no container publicado e no cabeçalho público de `/readyz`. O inventário
mostrou `EVA_LLM_CHAT_MODE=local` no runtime e no container antes da retirada.

## Alteração e controles

- O hook dos painéis retorna estado indisponível e não acessa sessão nem rede.
- O envio fica desabilitado e o painel informa
  “Assistente temporariamente indisponível”.
- Novos containers web/scheduler fixam `EVA_LLM_CHAT_MODE=disabled`.
- O input operacional `retire_private_llm=true` persiste somente essa chave nos
  arquivos de runtime. A alteração é idempotente, preserva os demais valores e
  metadados e cria cópias privadas antes da substituição atômica.
- A verificação de release exige o modo desativado nos containers e resposta
  imediata `503` / `llm_chat_not_enabled` no chat, sem chamada ao nó.
- Os aliases SSH locais dedicados foram retirados da configuração ativa.
  Sua referência está em `docs/operations/retired-llm-ssh-aliases-20260930.conf`,
  que não é um Include ativo. Chaves e known-hosts não foram apagados.

Nenhuma migração, Edge Function, credencial de scheduler, provedor, pagamento,
envio externo ou dado comercial é alterado por esta release.

## Dependências e dados históricos

O chat usa a antiga porta privada `11434`. Os coletores históricos de Aiqfome
usavam o helper `10.80.0.2:18765`; templates e documentação não comprovam jobs
ativos. A busca inicial na EVA não encontrou referências nos locais de cron e
systemd acessíveis nem processos dos dois coletores examinados. Isso não é
auditoria de todos os usuários ou serviços privilegiados.

Arquivos locais de Aiqfome, índices, snapshots e recibos devem ser preservados.
Sua existência não comprova conclusão total da coleta nem atualidade comercial.
Não remover `wg0`, regras compartilhadas ou peers sem inventariar seus donos.
A retirada de um peer e do encaminhamento salvo exige identificar o destino
exato; não é executada implicitamente pelo script de runtime.

## Aceite de publicação

Exigir CI no candidate, publicação forward-only, SHA público igual ao publicado,
web/scheduler saudáveis e únicos, modo desativado e chat sem upstream. Os testes
locais de login, CRM, propostas, checkout e primeiro acesso devem passar.
Jornadas autenticadas em produção requerem sessão autorizada; testes locais
e `/readyz` não substituem essa prova. A certificação operacional final é um
recibo separado da documentação histórica.
