# Status do runtime de simulacao social

## Entregue nesta fase

- mapa 2.5D com rotas normalizadas distintas para desktop e mobile;
- avatar separado no DOM, preload de rota e restaurante, `router.prefetch` e transicao com reduced motion;
- runtime PlayCanvas separado do React em loader, registry, profiler, navegacao, personagem, interacao, camera e overlay;
- click/tap-to-move por raio da camera contra a malha de colisao, com fallback plano apenas no prototipo de desenvolvimento;
- adapter Recast carregado dinamicamente para navmesh offline;
- fallback por waypoints quando o navmesh nao esta disponivel;
- fila de interacoes para Marina e pistas;
- componente `anim` com state graph de locomocao, upper body e reacoes;
- comandos visuais da missao para reacao de Marina, sem mover score ou compliance para a engine;
- gate de producao v3 com `placeholder`, `candidate` e `approved`;
- first interactive frame e frame time medidos dentro do runtime;
- menu mobile em bottom sheet e WASD mantido apenas como opcao desktop;
- testes unitarios, E2E desktop/mobile, screenshots e gravacao do fluxo de viagem.

## Gate atual de producao

O manifesto publica o restaurante em `hybrid`. O modo `full3d` permanece bloqueado porque os seguintes itens ainda estao como `placeholder` ou ausentes:

- clean plate e layers finais da cidade;
- sprite atlas do consultor no mapa;
- `restaurant-scene-desktop.glb` e `restaurant-scene-mobile.glb`;
- collision GLB;
- navmesh binario gerado offline;
- anchors de spawn, aproximacao, foco e pistas;
- Consultor e Marina hero com LOD0/1/2;
- clips finais e validacao do state graph;
- environment atlas, reflection atlas e lightmaps;
- visual review aprovado e medicao em aparelho mobile real.

O gate nao deve ser contornado alterando apenas `preferredMode`. Schema e quality manager exigem simultaneamente as cenas finais desktop e mobile, collision, assets aprovados, navmesh, anchors, personagens, animacoes e `visualReviewPassed`.

O loader resolve `cdnBaseUrl` antes de entregar qualquer descritor ao PlayCanvas e baixa apenas o bundle da tela ativa. Mobile/economia usa LOD2 (com fallback para LOD1/0), desktop balanceado usa LOD1 e desktop de alta qualidade usa LOD0.

## Evidencias locais

- screenshots: `.omx/artifacts/gaming-visual/city-before-travel.png`, `city-during-travel.png` e `restaurant-hybrid-approved.png`;
- gravacao: arquivo WebM gerado em `.omx/artifacts/gaming-visual/` pelo teste `gaming-visual.spec.ts`;
- testes de fluxo: `tests/e2e/gaming.spec.ts` e `tests/e2e/gaming-visual.spec.ts`;
- auditoria anterior: `docs/game/SIMULATION_RUNTIME_AUDIT.md`.

## Validacao executada

- `npm run lint`;
- `npm run typecheck`;
- `npm test`;
- `npm run build`;
- `npm run test:e2e -- tests/e2e/gaming.spec.ts`;
- `npm run test:e2e -- tests/e2e/gaming-visual.spec.ts --project=chromium-desktop`.

## Proximo pacote de arte

1. Produzir a cidade limpa e o atlas do avatar.
2. Consolidar o restaurante em Blender, com escala em metros e materiais PBR compartilhados.
3. Gerar collision, navmesh e anchors a partir da mesma revisao da cena.
4. Exportar personagens e animacoes finais com LODs.
5. Atualizar o manifesto primeiro para `candidate` e executar QA.
6. Alterar para `approved` somente depois de budget, teste visual e aparelho mobile aprovados.
