# Plano de aquisicao de assets - Operacao Cuidado Real

## Regra de entrada no projeto

Nenhum asset 3D entra no build de producao sem todos os campos abaixo preenchidos e revisados. Arquivos-fonte adquiridos ficam no cofre de arte da Yatta e nao no repositorio publico; o app recebe apenas derivados GLB/KTX2 otimizados para Web.

Checklist obrigatorio por asset:

- [ ] licenca permite uso comercial;
- [ ] licenca permite incorporacao e distribuicao em jogo Web;
- [ ] nao e `Reference Only` nem `Editorial Use Only`;
- [ ] possui GLB, glTF, FBX ou arquivo Blender exportavel;
- [ ] possui texturas PBR e UV mapping correto;
- [ ] informa poligonos e resolucao das texturas;
- [ ] possui rig, animacoes e morph targets quando aplicavel;
- [ ] possui LODs ou permite otimizacao;
- [ ] nao possui marcas reais sem autorizacao;
- [ ] nao depende de shader exclusivo do Unreal ou plugin proprietario;
- [ ] comprovante de aquisicao foi arquivado.

## 1. Assets gratuitos

| Asset | Fonte / identificador | Fornecedor | Licenca | Comercial / Web | Formatos | Poligonos / texturas | Rig / animacao / morph / LOD | Comprovante | Estado |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Restaurante modular | `https://quaternius.com/packs/sushirestaurantkit.html` | Quaternius | CC0 | Sim / Sim | glTF, FBX, OBJ, Blend | Atlas compartilhado; modulos selecionados abaixo de 120 KB em GLB | N/A; composicao modular | `docs/game/licenses/open-game-assets.json` | Somente prototipo de desenvolvimento; bloqueado em producao pelo manifest v3 |
| Consultor e Marina funcionais | `https://kenney.nl/assets/blocky-characters` | Kenney | CC0 | Sim / Sim | GLB, FBX, OBJ | 216 vertices renderizados por personagem; textura 1K | Rig e 27 clips; sem morph; GLB de 103-105 KB | `docs/game/licenses/open-game-assets.json` | Somente prototipo de desenvolvimento; status `placeholder` |
| HDRI restaurante | `https://polyhaven.com/a/warm_restaurant` | Poly Haven | CC0 | Sim / Sim | HDR | 1K, 1,66 MB | N/A | `docs/game/licenses/polyhaven-restaurant-assets.json` | Incorporado no prototipo; atlas final e lightmaps ainda ausentes |
| Props PBR restaurante | `dining_chair_02`, `bar_chair_round_01`, `small_wooden_table_01`, `potted_plant_02`, `electric_stove` | Poly Haven | CC0 | Sim / Sim | GLB derivado de glTF | 0,4-2,8 MB por GLB; texturas PBR | Sem rig; LOD ausente | `docs/game/licenses/polyhaven-restaurant-assets.json` | Incorporados na biblioteca, reservados para passe de arte |
| HDRI noturno neutro | `https://polyhaven.com/hdris/night` | Poly Haven | CC0 | Sim / Sim | HDR, EXR | 1K a 16K, conforme download | N/A | Captura da pagina do asset + `https://polyhaven.com/license` | Candidato, nao baixado |
| Madeira escura PBR | `https://polyhaven.com/textures/wood` | Poly Haven | CC0 | Sim / Sim | PNG/JPG, mapas PBR | Escolher 1K mobile e 2K desktop | N/A | Captura da pagina do asset + licenca | Candidato, nao baixado |
| Piso/concreto PBR | `https://polyhaven.com/textures/concrete` | Poly Haven | CC0 | Sim / Sim | PNG/JPG, mapas PBR | Escolher 1K mobile e 2K desktop | N/A | Captura da pagina do asset + licenca | Candidato, nao baixado |
| Metal preto PBR | `https://polyhaven.com/textures/metal` | Poly Haven | CC0 | Sim / Sim | PNG/JPG, mapas PBR | Escolher 1K mobile e 2K desktop | N/A | Captura da pagina do asset + licenca | Candidato, nao baixado |
| Animacoes humanoides | `https://www.mixamo.com/` | Adobe Mixamo | Royalty-free conforme FAQ Adobe | Sim / Sim, incorporadas ao jogo | FBX | N/A | Rig bipedal e clips; sem morphs/LODs | Adobe ID da Yatta + registro do download + `https://helpx.adobe.com/creative-cloud/faq/mixamo-faq.html` | A adquirir apos personagens finais |
| Neo City | Kit gratuito `Neo City` | KitBash3D | Licenca KitBash conforme tier da empresa | Sim, dentro de Larger Work / confirmar tier Yatta | FBX/OBJ via Cargo, conforme kit | Registrar apos download | Sem personagem; LOD a produzir | Recibo zero + licenca/tier selecionado | Bloqueado ate validacao de tier e checkout |

Notas de licenca:

- Poly Haven declara todos os assets como CC0, inclusive para uso comercial.
- Mixamo permite personagens e animacoes em jogos comerciais, mas o download deve ser feito por uma conta Adobe identificada e arquivado.
- KitBash3D exige o tier correspondente ao tamanho da empresa mesmo em kits gratuitos; nenhum arquivo sera baixado antes dessa confirmacao.

## 2. Assets pagos

| Asset | Fonte / identificador | Fornecedor | Licenca necessaria | Comercial / Web | Formatos esperados | Poligonos / texturas | Rig / animacao / morph / LOD | Comprovante | Estado |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Cidade modular noturna | Kit urbano compativel no `https://kitbash3d.com/` ou `https://www.fab.com/` | KitBash3D ou Fab | Team/Business correta; nunca Reference Only | Confirmar por SKU antes da compra | FBX/OBJ/Blend; GLB apos Blender | LOD0 <= 700k tris no setor visivel; atlas 1K/2K | LOD0/1/2 obrigatorios | Nota fiscal, EULA e pagina do SKU | Ausente |
| Restaurante contemporaneo | SKU a selecionar em `https://www.fab.com/` ou `https://www.blendkit.com/` | Fab ou Blendkit | Licenca comercial com distribuicao em jogo | Confirmar por SKU | Blend/FBX/GLB | Shell <= 250k tris; props <= 200k; texturas 1K/2K | LODs a produzir quando ausentes | Nota fiscal/EULA/SKU | Ausente |
| Consultor MobiMedical | Character Creator + componentes aprovados | Reallusion | Licenca que cubra jogo Web e protecao dos modelos | Requer validacao juridica por SKU/EULA | CC/FBX, GLB derivado | LOD0 <= 80k; LOD1 <= 45k; LOD2 <= 20k; 2K/1K | Rig humanoide, face, morphs e 3 LODs | Pedido, EULA, lista de componentes | Ausente e bloqueado por licenca |
| Marina Rocha | Character Creator + componentes aprovados | Reallusion | Licenca que cubra jogo Web e protecao dos modelos | Requer validacao juridica por SKU/EULA | CC/FBX, GLB derivado | Mesmos limites do Consultor | Rig humanoide, face, morphs e 3 LODs | Pedido, EULA, lista de componentes | Ausente e bloqueado por licenca |
| Animacoes premium | ActorCore | Reallusion | Licenca do pack e uso em jogo Web confirmados | Confirmar por pack | FBX | N/A | idle, walk, turn, listen, talk, reactions | Pedido/EULA/pack | Opcional; Mixamo e primeira alternativa |

Alerta juridico: a EULA Reallusion consultada permite jogos e servicos interativos em alguns trechos, mas tambem impoe restricoes a conteudo incorporado em aplicacoes e exige medidas contra extracao dos modelos. O SKU e o uso Web devem receber confirmacao escrita da Reallusion antes da compra.

## 3. Assets personalizados

| Asset | Origem | Fornecedor | Licenca / titularidade | Formato final | Especificacao | Comprovante | Estado |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Referencia visual da cidade | `ChatGPT Image 11 de jul. de 2026, 10_50_55 (2).png` | Fornecido pela Yatta | Confirmar titularidade interna; uso atual como referencia/fallback 2.5D | AVIF + WebP responsivos | Desktop 1680x945; mobile derivado com art direction | Arquivo original e registro desta entrega | Disponivel |
| Referencia visual do restaurante | `ChatGPT Image 11 de jul. de 2026, 10_50_54 (1).png` | Fornecido pela Yatta | Confirmar titularidade interna; uso atual como referencia/fallback 2.5D | AVIF + WebP responsivos | Desktop 1680x945; mobile derivado com art direction | Arquivo original e registro desta entrega | Disponivel |
| Uniforme Consultor | Direcao MobiMedical | Artista 3D contratado | Cessao comercial para Yatta/MobiMedical | Texturas KTX2 + GLB derivado | Polo escura, simbolo autorizado, variantes 1K/2K | Contrato e aprovacao de marca | Ausente |
| Roupa e cracha Marina | Direcao MobiMedical | Artista 3D contratado | Cessao comercial para Yatta/MobiMedical | Texturas KTX2 + GLB derivado | Corporativo, sem dados pessoais reais | Contrato e aprovacao | Ausente |
| Letreiro Sabor & Brasa | Marca ficticia do jogo | Blender / equipe Yatta | Titularidade Yatta | GLB + emissive KTX2 | Sem marca real | Arquivo-fonte e aprovacao | Ausente |
| Plataforma MobiMedical | Identidade MobiMedical | Blender / equipe Yatta | Uso de marca autorizado | GLB | LOD0/1/2, emissive ciano | Arquivo-fonte e aprovacao | Ausente |

## 4. Assets ainda ausentes

Prioridade P0 bloqueia `full3d`; P1 melhora a cena; P2 e acabamento.

| Prioridade | Asset | Responsavel sugerido | Fallback aprovado |
| --- | --- | --- | --- |
| P0 | Consultor hero LOD0/1/2 com rosto, uniforme e morphs | Character artist + Blender | Cenario hibrido fotografico |
| P0 | Marina hero LOD0/1/2 com rosto, cracha e morphs | Character artist + Blender | Cenario hibrido fotografico |
| P0 | Bundle unico do restaurante desktop/mobile | Environment artist + Blender | Cenario hibrido fotografico |
| P0 | Collision GLB, navmesh offline e anchors JSON | Technical artist + Blender/Recast | Interacoes hibridas HTML |
| P1 | Animacoes faciais e dialogo premium | Mixamo ou ActorCore + retarget | Idle, walk, interacao e reacoes CC0 |
| P1 | NPCs chef, garcom e clientes | Biblioteca licenciada + Blender | NPCs pre-renderizados na referencia |
| P1 | HDRI/reflection e lightmaps | Poly Haven + Blender | Iluminacao fotografica da referencia |
| P0 | Clean plate da cidade, layers e sprite/atlas do consultor | Technical artist + Blender | Composicao atual apenas como referencia temporaria |
| P2 | Audio ambiente e UI | Sound designer/biblioteca licenciada | Experiencia silenciosa com legendas |
| P2 | Depth maps cidade/restaurante | Technical artist | Parallax por camadas CSS controlado |

## Pipeline Blender obrigatorio

1. Importar somente o arquivo licenciado e registrar o SKU.
2. Normalizar escala em metros, eixo vertical e pivots.
3. Remover marcas reais, materiais duplicados e geometria invisivel.
4. Validar UVs e converter materiais para PBR metal/roughness.
5. Produzir LOD0, LOD1 e LOD2 e colisores simplificados.
6. Aplicar lightmaps/atlases e texturas 1K mobile, 2K desktop.
7. Exportar GLB separado por ambiente, props, colisao e personagem.
8. Aplicar Draco/Meshopt e KTX2 quando o pipeline PlayCanvas estiver validado.
9. Verificar animacoes, morphs, root motion e retargeting.
10. Executar auditoria de tamanho, triangulos, draw calls e licenca antes de publicar no CDN.

## Quality gates de aquisicao

- cidade hibrida: ate 900 KB AVIF desktop e 500 KB AVIF mobile;
- restaurante hibrido: ate 900 KB AVIF desktop e 500 KB AVIF mobile;
- cena full3d restaurante inicial: ate 15 MB comprimidos desktop e 8 MB mobile;
- personagem LOD0: ate 5 MB comprimido; LOD2: ate 1.8 MB;
- texturas: 1K mobile e 2K desktop, salvo justificativa visual;
- 30 FPS estaveis em celular intermediario e 60 FPS desejaveis em desktop;
- nenhuma URL de asset espalhada em componente React: tudo passa pelo manifesto versionado.
