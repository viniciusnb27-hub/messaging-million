# EVA Orchestrator Under-10 — prebuild operacional

Este diretório documenta a cápsula determinística que reduz a rodada final do Codex a menos de dez minutos sem retirar escopo.

## Entradas

```text
docs/eden/EDEN-EVA-ORCHESTRATOR-UNDER10-SEALED-20260818.md
docs/eden/specs/eva-orchestrator-under10-capsule-20260818.json
scripts/eden/materialize-eva-orchestrator-under10.mjs
scripts/eden/finalize-eva-orchestrator-under10.mjs
scripts/eden/eva-orchestrator-under10.sh
```

## Fontes imutáveis

```text
00985eba6e2d726bb4e4ce44474b956bb8036ef6  Orquestra M0
056a1f39a0c577c2a337a52e59588c85bb2d0245  Orquestra M1/Seller
f0ff4642f3eb60ba6f47087313f22728d81a96de  Autonomia comercial
4bcf47d84f5764914dba3d8732d50f4482972db1  Base main selada
```

## Fluxo

```bash
bash scripts/eden/eva-orchestrator-under10.sh check
bash scripts/eden/eva-orchestrator-under10.sh materialize
bash scripts/eden/eva-orchestrator-under10.sh verify
```

Depois da pré-certificação do mesmo SHA:

```bash
bash scripts/eden/eva-orchestrator-under10.sh execute
```

## Proteções

- `off` por padrão;
- agente legado preservado por ID e hash;
- um agente customer-facing por turno;
- auditor com efeito zero;
- nenhuma chamada real de canal ou pagamento;
- nenhuma migration ou Edge Function aplicada remotamente;
- drift da `main` ou de hotspot causa `NO_GO`;
- execução final acima de 600 segundos causa `NO_GO`.

## Conteúdo

O materializador traz seletivamente os arquivos completos dos prebuilds, gera os adapters canônicos, migration, pgTAP, prompt registry e seal SHA-256. O finalizador corrige renames determinísticos e recalcula o selo depois da formatação. A Action gera um patch portátil e evidência para o mesmo SHA.
