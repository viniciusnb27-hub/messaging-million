# Lacunas de assets - Operacao Cuidado Real

## Auditoria atual

| Area | Estado encontrado | Diferenca para a referencia | Decisao segura |
| --- | --- | --- | --- |
| Mapa | Cards React sem ambiente visual | Sem cidade, profundidade, personagem ou hotspots espaciais | Ativar mapa hibrido 2.5D com a referencia fornecida |
| Restaurante | Interior modular CC0 renderizado no PlayCanvas | Direcao low-poly ainda abaixo da referencia cinematografica | Funcional em 3D; manter hibrido como fallback e planejar passe de arte P1 |
| Consultor | GLB CC0 rigado com idle, walk e reacoes | Ainda sem uniforme MobiMedical, rosto realista, morphs ou LODs distintos | Ativo como personagem funcional; substituir pelo hero asset no mesmo contrato |
| Marina | GLB CC0 rigado com idle e reacoes | Ainda sem rosto realista, cracha, morphs ou LODs distintos | Ativa como NPC funcional; substituir pelo hero asset no mesmo contrato |
| NPCs | Ausentes ou geometricos | Sem chef, garcom, clientes e gerente convincentes | Usar somente os NPCs presentes no pre-render aprovado |
| Iluminacao | HDRI `warm_restaurant` como skybox + luz direcional e preenchimento | IBL pre-filtrado e lightmap assado ainda ausentes | Iluminacao dinamica ativa; prefilter/lightmap permanecem melhoria P1 |
| Audio | Ausente | Sem ambiencia do restaurante | Experiencia silenciosa com texto/legendas |

## Estado do pacote `full3d`

O pacote funcional está desbloqueado desde o manifesto v2: restaurante modular, dois personagens rigados, animações incorporadas, movimentação livre, câmera em terceira pessoa e HDRI. Os arquivos abaixo descrevem o destino de arte hero; não bloqueiam mais a jogabilidade.

Todos os arquivos devem ter comprovante no plano de aquisicao.

```text
public/game/
|-- characters/
|   |-- consultant/consultant-lod0.glb
|   |-- consultant/consultant-lod1.glb
|   |-- consultant/consultant-lod2.glb
|   |-- marina/marina-lod0.glb
|   |-- marina/marina-lod1.glb
|   `-- marina/marina-lod2.glb
|-- animations/
|   |-- idle.glb
|   |-- walk.glb
|   |-- listen.glb
|   |-- talk-neutral.glb
|   |-- talk-explain.glb
|   |-- react-positive.glb
|   `-- react-concerned.glb
`-- environments/
    |-- city/city-map-lod0.glb
    |-- city/city-map-lod1.glb
    |-- city/city-night.hdr
    |-- restaurant/restaurant-shell.glb
    |-- restaurant/restaurant-props.glb
    |-- restaurant/restaurant-collision.glb
    |-- restaurant/restaurant-lightmap.ktx2
    `-- restaurant/restaurant-reflection.hdr
```

## Politica de fallback

1. `full3d` so e selecionado quando manifesto, arquivos e quality gates estiverem validos.
2. Na ausencia de qualquer P0, o usuario recebe `hybrid`, identificado na interface como cenario hibrido otimizado.
3. Falha do manifesto ou da imagem ativa o `essential` sem perder checkpoint ou pontuacao.
4. Em desenvolvimento, o diagnostico informa exatamente quais grupos continuam ausentes.
5. Nenhuma primitiva visual substitui silenciosamente os personagens ou o ambiente final.
