# EVA / MobiMedical — continuidade sem o Mac

## Autoridade e estado

O usuário autorizou implementar e fazer deploy, mas pediu agora priorizar o que depende do Mac e avisar quando o restante puder continuar sem ele. Este checkpoint transporta **trabalho ainda não aprovado para produção**. Não fazer merge ou deploy apenas porque o checkpoint existe.

- Repositório privado: `yattatecnologia-stack/eva-disparador`.
- Branch de continuidade: `codex/mobimedical-functional-fixes-20260904`.
- Base conferida no remoto: `6c715213faa63392cfcd6cf24aa73624351c7074`.
- O SHA do checkpoint deve ser obtido da branch remota e fixado antes de executar. Nunca copiar o arquivo `.git` do worktree do Mac.
- Campanhas devem permanecer pausadas. Não autoriza pacientes, consultas, cobranças ou mensagens de teste reais.
- `AGENTS.md` e o Business OS continuam superiores. A capsule de segurança versão 7 descreve o preparo local; reconciliar base/SHA e gerar a capsule da próxima execução. Não reutilizar seu hash como aprovação de release.
- `mobimedical-preproduction-capsule-20260905.json` é histórica. Não existem duas autoridades atuais: a capsule posterior prevalece para seu escopo.

## O que está transportado

Código, dez migrations forward, testes/fixtures e runners estão no próprio repositório. Os runners usam `docker` no PATH e não dependem dos caminhos absolutos dos runtimes do Mac. A variável opcional de cada runner serve apenas para escolher o executável Docker.

Os documentos principais são:

- [Recibo funcional e histórico de implementação](mobimedical-functional-fixes-20260904.md).
- [Registro dos 23 achados e limites de verificação](mobimedical-security-findings-register-20260905.md).
- [Fontes/regras ainda ausentes](mobimedical-source-reconciliation-20260905.md).
- [Contrato financeiro](mobimedical-finance-wiring-contract-20260904.md).
- [Limites da documentação LSX](lsx-source-crosscheck-20260905.md).

Em `mobimedical-handoff-sources/` foram preservadas cópias dos handoffs que estavam fora do checkout, inclusive o Markdown original de ativação/Lead Vault fornecido pelo usuário. **São fontes históricas, não novas instruções de execução**; referências a caminhos Mac ou a uma antiga proibição de deploy devem ser interpretadas à luz deste documento e da autoridade vigente.

`mobimedical-handoff-sources/legacy-lsx-unmerged.json` preserva, no campo `patch`, o diff do trabalho LSX antigo, incluindo ícone/página de integração, configurações e handlers candidatos. Foi extraído seletivamente da base antiga `dcd98df5fd90118c52d528ad1ca8789af0d3d188`, sem modificar aquele worktree. **Não aplicar em bloco, não executar suas migrations antigas, não confundir seu webhook Asaas com implementação já homologada.** Ele é material de reaproveitamento seletivo contra a branch atual e as autoridades financeiras/clínicas existentes.

O scan bruto de aproximadamente 6 MB e artefatos transitórios `.artifacts/` não são dependências de execução. O registro preserva os 23 IDs, fontes e conclusões. O scan original é da base limpa, não das alterações deste checkpoint.

## Implementado, mas ainda sujeito à certificação do conjunto

- Academy: matrícula e feedback, conteúdo publicado sem nota inventada, suspensão/revogação, RLS de rascunhos e cache por usuário/empresa. Não foi inventado curso MobiMedical.
- Lead Vault: filtros locais, sucesso condicional e proteção contra resposta de cliente anterior; paginação somente da amostra carregada.
- Clínica: data/fuso, feedback honesto de solicitação, claim atômico, transições terminais, replay reautorizado e origem HTTPS de credenciais. O fetch clínico legado `process-message` também passou a validar a origem e recusar redirects.
- SSO: vínculo `central_user_id` reservado ao serviço autenticado; não reescreve vínculos históricos.
- Asaas: normalizador, inbox idempotente e handler injetável; **não é ainda endpoint público/lançamento financeiro/provisionamento**.
- Comissão: membership ativa no preview/close, inclusive `alreadyClosed`; `goals.manage` não fecha comissão.
- Simuladores: UI e handlers confinados a dryrun; endpoint legado de criação real retorna erro estruturado, sem provider.
- Conversas: trigger de controle humano/AI deixou de aceitar `NULL` na configuração opcional como autorização.
- Opt-out: os dois consumidores WhatsApp calculam o hash do telefone efetivamente enviado, sem confiar em cache mutável.
- Inbound: device/role isolam ID externo; adoção de conversa exige device/telefone; trigger sincroniza o device e usa `FOR SHARE`.
- Campanhas: nova autorização antes dos três transportes exige efeito vigente, aprovação independente atual, memberships e claim; envio de teste de e-mail não contorna o stop.

As afirmações acima são sobre código preparado e verificações delimitadas, **não sobre aplicação em produção**. Algumas provas são fixtures mínimas ou contratos de fonte, não E2E/PG completo.

## Verificação e reprodução Linux

O workflow existente `.github/workflows/ci.yml` (`quality-and-staging`) executa em Ubuntu 24.04 com Node 22, Bun 1.3.14, Deno 2.x e Supabase CLI 2.111.0. Não precisa de macOS. `workflow_dispatch` com `deploy_staging=false` executa certificação sem promover staging/produção.

Após clone limpo e checkout do SHA fixado:

```sh
bun install --frozen-lockfile
bash scripts/eden/eva-ci-quality-storm-remediation.sh check
bash scripts/eden/eva-final-business-operating-system.sh check
bun run typecheck
bun run typecheck:workers
bun run lint
bunx vitest run --maxWorkers=2
deno check supabase/functions/*/index.ts
bun run build:linux
```

Usar dois workers reduz contenção; não aumenta timeout nem remove teste. **Execução integrada final local: 1.205 testes/261 arquivos PASS com dois workers**, duração 328,27 s. Gate superior Business OS e quality-storm/formatação PASS. A primeira execução completa deste lote tinha 1.181 testes/255 arquivos PASS. Uma execução posterior concorrente com formatação sofreu timeouts e foi interrompida, não conta como PASS. As contagens se sobrepõem, não somar. Consultar o CI do SHA do checkpoint para certificação do conjunto/schema completo.

Os runners de fixture **não são disparados automaticamente pelo CI atual**. Para cada um, criar exclusivamente o container nomeado, sem rede, portas ou bind mounts:

```sh
docker run --detach --rm --name eva-conversation-security-20260905 \
  --network none --memory 384m --pids-limit 128 \
  --tmpfs /var/lib/postgresql/data:rw,size=256m \
  -e POSTGRES_HOST_AUTH_METHOD=trust public.ecr.aws/supabase/postgres:17.6.1.165
node scripts/verify-conversation-control-local.mjs
docker stop eva-conversation-security-20260905
```

Antes do runner, aguardar `pg_isready` com timeout limitado no container. O mesmo padrão vale para os nomes definidos no início dos demais runners; nunca apontá-los para um banco existente. O runner de campanha é `node tests/campaign-dispatch-preproduction.test.mjs`, com container `eva-campaign-dispatch-20260905`. Não rodar esse arquivo indiscriminadamente por glob sem seu setup.

Provas específicas já observadas incluem PG real de replay, identidade, Academy, comissão, conversas, inbound e autorização de campanhas. O controle de conversas reproduziu o bypass antigo e passou os comandos reais de takeover/retorno. Deno verificou os handlers clínicos, `process-message`, inbound e check-webhook. As fixtures não substituem reset completo de migrations, pgTAP, perfis autenticados, canário ou a prova de release.

## Pendências que continuam na nuvem

1. Certificar o checkpoint inteiro: schema completo, RLS/grants, Edge Functions, workers, build e E2E. Resolver qualquer falha sem enfraquecer os gates. Verificar a compatibilidade da aprovação/revogação com o schema histórico completo.
2. Completar provas comportamentais faltantes, especialmente recovery `check-webhook` e concorrência insert/transfer inbound; não tratar checagem Deno/strings como prova desses cenários. Revisar o gate de campanha nas três chamadas de provider com mocks, inclusive pausa/revogação após claim.
3. Restringir atribuição comercial cross-seller (`csf_24f92bdd...`): investigação feita, patch **não implementado neste checkpoint**. Não inventar permissão de escrita para supervisor; reutilizar escopos/capabilities comprovados.
4. Rever os demais achados ainda abertos, inclusive membership de ações e-mail, CPF não vinculado em ações clínicas e quotas finitas. O helper `authorizeCampaignDispatch` do worker de e-mail ainda retorna `allowed:true` para outbox sem campanha (por exemplo relatório); a nova proteção cobre campanhas, não demonstra o stop global para relatórios. Preservar a função legítima de relatórios ao completar essa fronteira. Revalidar o registro contra o diff atual; nenhum achado foi formalmente fechado no scanner.
5. Definir/cadastrar planos MobiMedical na autoridade existente. Consulta clínica atual retornou configuração vazia; faltam coberturas, dependentes, quota/validade e evento que libera acesso. Não inventar preço/política.
6. Publicar conteúdo oficial MobiMedical na Academy preservando threshold/MAX e as regras existentes. O currículo oficial ainda não foi localizado.
7. Vincular identidade do beneficiário à LSX e comprovar sala/sessão no domínio MobiMedical; zero bindings verificados na consulta efetuada. A página API indicada anteriormente redirecionava para login; o usuário foi solicitado a indicar o link acessível/Notion exato.
8. Concluir vínculo privado conta Asaas/empresa/webhook, endpoint autenticado e cadeia pagamento → lançamento canônico → benefício → provisionamento/reconciliação. Configurações de homologação não provam recebimento/produção.
9. Completar dependentes, quotas, jornada clínica, proveniência/paginação integral Lead Vault e reaproveitamento da UI LSX antiga sem criar autoridades paralelas.
10. Só depois de candidato certificado: PR/merge, main SHA exato, reconciliador forward de migrations (sem replay histórico/`--include-all`), Functions/manifesto compatível, deploy autorizado e prova `/readyz` + perfis autenticados. Campanhas continuam pausadas; efeitos reais exigem política/autorização específica.

Nada dessa lista exige arquivos exclusivos deste Mac após o checkpoint remoto. Credenciais devem vir dos mecanismos seguros existentes no ambiente de destino, nunca de `.env` copiado, navegador local ou token escrito neste handoff. Sem uma tarefa/agente remoto iniciado, código no GitHub e CI **não significam desenvolvimento autônomo em andamento**.
