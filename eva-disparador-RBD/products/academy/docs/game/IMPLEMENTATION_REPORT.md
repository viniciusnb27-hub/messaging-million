# Relatório de implementação visual

## Entrega atual

- mapa cinematográfico em modo híbrido 2.5D;
- restaurante cinematográfico em modo híbrido 2.5D;
- versões AVIF responsivas e fallback WebP;
- parallax reduzido e desativado com `prefers-reduced-motion`;
- hotspots de distrito, Marina e pistas orientados pelo manifesto;
- contrato de assets validado com Zod;
- seleção explícita `full3d | hybrid | essential`;
- carregamento abortável e progresso visual;
- perfil automático `economy | balanced | high`;
- diagnóstico de FPS, tempo de carregamento e motivo do fallback apenas em desenvolvimento;
- telemetria categórica sem caminhos locais ou dados sensíveis;
- Modo Essencial com a mesma missão, checkpoint e pontuação.
- restaurante PlayCanvas 3D composto por módulos CC0, com câmera em terceira pessoa;
- movimentação por WASD, setas e controles de toque;
- Consultor e Marina rigados com transições `idle`/`walk` e reações incorporadas;
- HDRI Poly Haven aplicado como skybox, com iluminação dinâmica otimizada por perfil;
- fallback automático para experiência essencial quando WebGL falha.

## Assets incorporados

| Arquivo | Origem | Uso | Tamanho aproximado |
| --- | --- | --- | --- |
| `city-desktop-target.png` | fornecido pela Yatta | referência preservada | 2,16 MB |
| `restaurant-desktop-target.png` | fornecido pela Yatta | referência preservada | 1,91 MB |
| `city-desktop.avif` | derivado interno | produção desktop | 102 KB |
| `city-mobile.avif` | derivado interno | produção mobile | 44 KB |
| `restaurant-desktop.avif` | derivado interno | produção desktop | 53 KB |
| `restaurant-mobile.avif` | derivado interno | produção mobile | 26 KB |
| fallbacks WebP | derivado interno | navegadores sem AVIF | 103–173 KB |

Foram incorporados assets CC0 da Poly Haven, Quaternius e Kenney. A origem, licença, permissão Web e hashes estão em `docs/game/licenses/`. Mixamo, KitBash3D, Fab, Blendkit e Reallusion continuam opcionais para elevar a direção de arte, não para desbloquear a jogabilidade.

## Métricas observadas

Medição local em Chromium headless, build de desenvolvimento, sem GPU dedicada declarada:

| Perfil | Viewport | Mapa | Restaurante | FPS amostrado | Overflow horizontal | Console |
| --- | --- | --- | --- | --- | --- | --- |
| Desktop high | 1440 × 1100 | 18–46 ms | 31–37 ms | 54–60 | 0 px | sem erros |
| Mobile economy | 412 × 915 | 26 ms | 26–30 ms | 59–61 | 0 px | sem erros |

Os valores não substituem teste em aparelhos físicos. O modo híbrido tem peso muito abaixo dos limites definidos no plano de aquisição.

## Comparação com as referências

Pontos equivalentes:

- cidade noturna com profundidade, vias iluminadas e distritos legíveis;
- Consultor MobiMedical em corpo inteiro como ponto focal;
- restaurante adulto com madeira, metal, luz quente, plantas e cozinha aberta;
- Marina em corpo inteiro à frente do Consultor;
- HUD escuro/ciano, confiança, missão atual e CTA contextual;
- composição desktop ampla e art direction própria para retrato mobile.

Diferenças declaradas:

- o modo híbrido continua sem rotação livre, por definição do fallback;
- o modo 3D possui personagens rigados e animação em runtime, mas usa arte CC0 low-poly até a aquisição dos hero assets customizados;
- HDRI está ativo como skybox; IBL pré-filtrado, lightmap assado e navmesh com obstáculos permanecem refinamentos visuais/técnicos;
- a referência da cidade contém marcadores pré-renderizados; o hotspot disponível é uma camada acessível independente.

## Rotas

- mapa: `/app/gaming/mapa`;
- briefing: `/app/gaming/missoes/cozinha-nao-pode-parar`;
- restaurante: `/app/gaming/missoes/cozinha-nao-pode-parar/jogar?difficulty=guided`.

## Validação

```bash
npm run lint
npm run typecheck
npm test
npm run test:e2e -- tests/e2e/gaming.spec.ts
npm run build
```

Screenshots locais de QA ficam em `.omx/artifacts/gaming-visual/` e o veredito estruturado em `.omx/state/mobimedical-visual-fidelity/ralph-progress.json`.
