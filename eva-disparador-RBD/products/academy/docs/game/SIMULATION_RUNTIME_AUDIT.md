# Simulation Runtime Audit

Date: 2026-07-11

## Scope

This document audits the current `Gaming` module runtime for the MobiMedical simulation flow, with focus on the city map, restaurant scene, asset manifest, APIs, tests, and the main gaps against the requested "sim-like" interaction model.

Sources reviewed:

- `AGENTS.md`
- `C:\Users\micha\Downloads\PROMPT_IMPLEMENTACAO_SISTEMA_SIM_LIKE_YATTA.md`
- `C:\Users\micha\Downloads\PLANO_TECNICO_SISTEMA_SIM_LIKE_YATTA.md`
- `package.json`
- `src/features/mobimedical/gaming/**`
- `src/app/app/gaming/**`
- `src/app/api/gaming/**`
- `public/game/**`
- `tests/e2e/gaming.spec.ts`
- local Next docs required by `AGENTS.md`, especially:
  - `node_modules/next/dist/docs/01-app/01-getting-started/15-route-handlers.md`
  - `node_modules/next/dist/docs/01-app/03-api-reference/03-file-conventions/route.md`
  - `node_modules/next/dist/docs/01-app/01-getting-started/04-linking-and-navigating.md`

## Executive Summary

- The app is on `Next 16.2.10`, `React 19.2.4`, `PlayCanvas 2.20.6`, and `framer-motion 12.42.2`.
- The current city runtime is still a static hybrid image with HTML hotspots. There is no independent avatar, route state, animated travel, preload orchestration, or destination transition system.
- The current restaurant `full3d` runtime is a single `useEffect` PlayCanvas bootstrap with a hardcoded scene layout, fixed walk bounds, keyboard/touch directional movement, fixed-follow camera, and proximity-only Marina interaction.
- The current production gate is weak: `asset-manifest.json` marks restaurant `preferredMode: "full3d"` and accepts blocky placeholder characters plus embedded clips as a valid 3D package.
- Several manifest fields are not authoritative at runtime. The 3D scene ignores `full3d.shell`, `full3d.props`, and `full3d.collision`, assembling the environment from `restaurant-3d-layout.ts` instead.
- There is no navmesh, click-to-move, interaction queue, camera director, world-to-screen labels, runtime profiler, or typed scene event bridge.

## Runtime Baseline

- `package.json`
  - `next: 16.2.10`
  - `react: 19.2.4`
  - `react-dom: 19.2.4`
  - `playcanvas: 2.20.6`
  - `framer-motion: 12.42.2`
- Routing model
  - App Router with route handlers under `src/app/api/**`
  - Dynamic route params follow current Next behavior where `context.params` is a promise

## Current User Flow

1. `/app/gaming` shows the hub.
2. `/app/gaming/mapa` renders `GamingCityMapScene`.
3. Clicking the active district opens the mission briefing route, not a travel runtime.
4. `/app/gaming/missoes/[missionId]/jogar` renders `MissionPlayView`.
5. `MissionPlayView` renders `RestaurantScene`.
6. `RestaurantScene` chooses `essential`, `hybrid`, or `full3d` based on manifest + preferences.
7. `full3d` delegates to `RestaurantPlayCanvasScene`.

There is no city-to-district travel state machine. The current flow is still map -> briefing -> mission scene.

## Component and Module Inventory

### Runtime and scene selection

- `src/features/mobimedical/gaming/asset-loader.ts`
  - Loads `/game/manifests/asset-manifest.json`
  - Preloads only hybrid images
- `src/features/mobimedical/gaming/asset-manifest-schema.ts`
  - Validates a minimal v2 manifest
  - No `status`, navmesh, anchors, scene variants, lightmap array, or quality budget fields
- `src/features/mobimedical/gaming/quality-manager.ts`
  - Chooses only `economy | balanced | high`
  - Quality impacts are minimal
- `src/features/mobimedical/gaming/use-game-scene-assets.ts`
  - Selects scene mode
  - Measures load based on manifest fetch and optional image preload
  - FPS sample is page `requestAnimationFrame`, not PlayCanvas engine metrics

### Simulation-facing React components

- `components/gaming-city-map-scene.tsx`
  - Static city image
  - Percentage-based HTML hotspots
  - Pointer parallax only
- `components/restaurant-scene.tsx`
  - Essential fallback
  - Hybrid image + HTML hotspots
  - Full3D handoff to PlayCanvas component
- `components/restaurant-playcanvas-scene.tsx`
  - Entire engine bootstrap, asset loading, movement, camera, and Marina proximity logic in one component
- `components/mission-play-view.tsx`
  - Session creation
  - Clue inspection and dialogue dispatch
  - Analytics dispatch
  - Essential mode fallback and mission UI
- `components/gaming-views.tsx`
  - Hub, map, mission briefing, competency summary
- `components/gaming-settings-view.tsx`
  - Saves preferred mode and quality preference

### Domain modules

- `mission-definition.ts`
  - One published mission: `cozinha-nao-pode-parar`
- `mission-engine.ts`
  - Scoring, transitions, free-response classification
- `gaming-repository.ts`
  - DB-backed persistence with in-memory fallback
- `essential-mode-preference.ts`
  - LocalStorage-backed essential mode flag
- `restaurant-3d-layout.ts`
  - Hardcoded restaurant assembly, spawn points, and walk bounds

## Asset Audit

### Manifest currently in production

`public/game/manifests/asset-manifest.json`

- Version: `2`
- Visual target: `cinematic-web-realism`
- `city.preferredMode = "hybrid"`
- `city.full3d.available = false`
- `restaurant.preferredMode = "full3d"`
- `restaurant.full3d.available = true`
- Characters:
  - `consultant`: all LODs point to `/game/characters/kenney-blocky/consultant.glb`
  - `marina`: all LODs point to `/game/characters/kenney-blocky/marina.glb`
- Animations are marked available and embedded

### Assets effectively used by the current runtime

City hybrid:

- `/game/environments/city/city-desktop.avif`
- `/game/environments/city/city-desktop.webp`
- `/game/environments/city/city-mobile.avif`

Restaurant hybrid:

- `/game/environments/restaurant/restaurant-desktop.avif`
- `/game/environments/restaurant/restaurant-desktop.webp`
- `/game/environments/restaurant/restaurant-mobile.avif`

Restaurant full3d:

- Characters
  - `/game/characters/kenney-blocky/consultant.glb`
  - `/game/characters/kenney-blocky/marina.glb`
- Lighting
  - `/game/environments/restaurant/lighting/warm_restaurant_1k.hdr`
- Environment pieces assembled by code from `public/game/environments/restaurant/quaternius/*.glb`

### Assets present but not wired into the active runtime

- `public/game/environments/restaurant/props/*.glb`
  - `bar_chair_round_01.glb`
  - `dining_chair_02.glb`
  - `electric_stove.glb`
  - `potted_plant_02.glb`
  - `small_wooden_table_01.glb`
- `public/game/references/*.png`
  - used as visual references in the manifest, not as runtime scene assets

### Baked / flattened content in current backgrounds

City background findings from `public/game/environments/city/city-desktop.webp` and `public/game/references/city-desktop-target.png`:

- The consultant avatar is baked into the bitmap.
- District labels are baked into the bitmap.
- The neon platform under the avatar is baked into the bitmap.
- HUD/UI fragments are baked into the bitmap:
  - level/XP/energy header
  - mission panel
  - bottom navigation
  - CTA/button fragments
- The React layer adds new hotspots and cards on top of an image that already contains labels and UI.

Restaurant background findings from `public/game/environments/restaurant/restaurant-desktop.webp` and `public/game/references/restaurant-desktop-target.png`:

- Consultant and Marina are baked into the hybrid bitmap.
- Marina name/role text is baked into the bitmap.
- Speech bubble marker is baked into the bitmap.
- Restaurant logo/signage is baked into the bitmap.
- Background staff/customers are baked into the bitmap.
- The production hybrid image is a cropped render that still retains scene-specific overlay remnants.

### Approximate asset sizes on disk

- `city-desktop.avif`: `~99.6 KB`
- `city-desktop.webp`: `~168.9 KB`
- `restaurant-desktop.avif`: `~52 KB`
- `restaurant-desktop.webp`: `~100.5 KB`
- `warm_restaurant_1k.hdr`: `~1.6 MB`
- `consultant.glb`: `~102.3 KB`
- `marina.glb`: `~100.8 KB`
- PBR props library ranges roughly from `~404 KB` to `~2.7 MB` per GLB and is currently unused by the active runtime

## Placeholders, Hardcodes, and Runtime Shortcuts

### Placeholder / temporary production signals

- Blocky placeholders are still in the live 3D path:
  - `public/game/characters/kenney-blocky/consultant.glb`
  - `public/game/characters/kenney-blocky/marina.glb`
- All LOD slots resolve to the same placeholder GLB.
- Animation mapping is still placeholder-driven:
  - `listen -> idle`
  - `talkNeutral -> interact-right`
  - `talkExplain -> interact-left`

### Hardcoded city behavior

- No travel controller.
- No independent avatar entity.
- No route definitions.
- No transition state such as `idle/preloading/walking/arrived/transitioning`.
- No explicit `router.prefetch` orchestration beyond default `Link` behavior.

### Hardcoded 3D scene assembly

- `restaurant-3d-layout.ts` hardcodes:
  - floor tiling
  - wall tiling
  - furniture placement
  - decoration placement
  - player spawn
  - Marina spawn
  - walk bounds rectangle
- `RestaurantPlayCanvasScene` hardcodes:
  - key light and fill light
  - camera FOV and fixed follow offset
  - Marina proximity threshold (`distance < 2.2`)
  - movement speed
  - on-screen 3D labels
  - keyboard/mobile directional UX

### Manifest/runtime mismatches

- Runtime does not actually build the environment from:
  - `manifest.scenes.restaurant.full3d.shell`
  - `manifest.scenes.restaurant.full3d.props`
  - `manifest.scenes.restaurant.full3d.collision`
- Runtime uses `restaurant-3d-layout.ts` instead.
- LOD1 and LOD2 are declared in manifest but never used.
- `GameClue.position` exists in mission data but is not used to place scene interactions.

## API and Data Flow Audit

### Session and mission APIs

- `POST /api/gaming/sessions`
  - creates or resumes a mission session
  - accepts `missionId`, `mode`, `difficulty`, and local checkpoint
- `POST /api/gaming/sessions/[sessionId]/actions`
  - accepts `idempotencyKey`
  - supports:
    - `inspect`
    - `dialogue`
    - `free_response`
    - `complete`

### Analytics and preferences

- `POST /api/gaming/analytics`
  - allowed events:
    - `scene_loaded`
    - `scene_load_failed`
    - `game_fallback_activated`
    - `accessibility_mode_changed`
    - `quality_mode_changed`
- `PATCH /api/gaming/preferences`
  - supports:
    - `preferredMode`
    - `qualityPreference`
    - `leaderboardOptIn`

### Other gaming API surface

- `POST /api/gaming/practice`
  - practice answer submission

### Important runtime gaps in the API bridge

- There is no scene runtime command bus for `focusNpc`, `npcReaction`, `speaker`, `inspectClue`, or camera preset changes.
- There is no typed scene event bridge such as `playerArrived`, `interactionSelected`, `clueInspected`, or `sceneReady`.
- `scene_loaded` is fired from `useGameSceneAssets` before the 3D runtime finishes loading; for `full3d`, the analytics event is earlier than actual PlayCanvas readiness.
- The current checkpoint only stores `discoveredClueIds` and `selectedActionIds`, not world position, interaction queue, camera state, or richer runtime context.

## Current Test Coverage

### Unit / integration tests in `src/features/mobimedical/gaming`

- `access.test.ts`
  - access gating by env flag, pilot ids, and root admin
- `asset-manifest-schema.test.ts`
  - validates hybrid fallback and minimal full3d gate logic
- `gaming-repository.test.ts`
  - in-memory session resume, idempotency, XP rules, access isolation
- `mission-engine.test.ts`
  - scoring, compliance caps, free response classification, duplicate action handling
- `mission-schema.test.ts`
  - validates published mission schema and duplicate/fact integrity
- `practice-engine.test.ts`
  - practice catalog totals, answer scoring, XP title mapping

### E2E coverage

- `tests/e2e/gaming.spec.ts`
  - complete accessible restaurant mission flow
  - persisted practice feedback in `Plantao Comercial`
  - city -> PlayCanvas restaurant smoke path, including screenshot capture and a short WASD movement check

### Not covered today

- No unit tests for:
  - `gaming-city-map-scene.tsx`
  - `restaurant-scene.tsx`
  - `restaurant-playcanvas-scene.tsx`
  - `use-game-scene-assets.ts`
  - `quality-manager.ts`
  - `essential-mode-preference.ts`
- No tests for:
  - click-to-move
  - navmesh/pathfinding
  - camera occlusion
  - runtime profiler metrics
  - manifest approval/status gates
  - reduced-motion city travel
  - WebGL loss and recovery
  - checkpoint resume inside 3D runtime
  - visual regression comparison against reference targets

## Main Gaps Against the Requested Sim-Like Target

### City map

- No clean plate city background.
- No separated avatar.
- No route animation or district travel.
- No preload pipeline tied to destination travel.
- No foreground occlusion or map layer system.

### Restaurant runtime

- No click-to-move.
- No navmesh.
- No obstacle avoidance.
- No action queue.
- No interaction anchors.
- No contextual object interactions in 3D.
- No conversation camera presets.
- No NPC reaction system driven by mission outcome.
- No `anim` state graph; still uses legacy `animation` component.

### Production gating and observability

- No `placeholder | candidate | approved` asset status.
- No hero-asset gate preventing placeholder characters from enabling `full3d`.
- No real runtime profiler for frame time, draw calls, triangles, or first interactive frame.
- No authoritative distinction between "manifest ready" and "scene interactive".

## Audit Verdict

The current Gaming module is functional as a mission delivery surface, but it is not yet a social-simulation runtime. The city is still a static hybrid image with HTML navigation, and the restaurant 3D path is still a placeholder PlayCanvas prototype with hardcoded scene assembly, keyboard-first locomotion, and no navmesh or interaction runtime.

The highest-risk issues for the next implementation phase are:

- `full3d` is already enabled by placeholder assets.
- The manifest is not the source of truth for environment assembly.
- Analytics overstate scene readiness.
- The current 3D path has no scalable runtime architecture for movement, interactions, camera, or profiling.
