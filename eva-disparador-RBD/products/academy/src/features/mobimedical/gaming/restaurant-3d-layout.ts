export type RestaurantModelPlacement = {
  asset: string;
  position: [number, number, number];
  rotation?: [number, number, number];
  scale?: number;
};

const ROOT = "/game/environments/restaurant/quaternius";

const floor = Array.from({ length: 48 }, (_, index): RestaurantModelPlacement => ({
  asset: `${ROOT}/${index < 12 ? "floor-kitchen1" : "floor-wood"}.glb`,
  position: [(index % 8) * 2 - 7, 0, Math.floor(index / 8) * 2 - 5],
  scale: 2,
}));

const backWall = Array.from({ length: 8 }, (_, index): RestaurantModelPlacement => ({
  asset: `${ROOT}/${index === 3 ? "wall-door" : index < 3 ? "wall-redwood" : "wall-normal"}.glb`,
  position: [index * 2 - 7, 0, -6],
  scale: 2,
}));

const sideWall = Array.from({ length: 6 }, (_, index): RestaurantModelPlacement => ({
  asset: `${ROOT}/${index === 2 ? "wall-shelves" : "wall-normal"}.glb`,
  position: [-8, 0, index * 2 - 5],
  rotation: [0, 90, 0],
  scale: 2,
}));

export const restaurant3dLayout: RestaurantModelPlacement[] = [
  ...floor,
  ...backWall,
  ...sideWall,
  { asset: `${ROOT}/environment-counter-straight.glb`, position: [-4.8, 0, -3.7], scale: 1.7 },
  { asset: `${ROOT}/environment-counter-sink.glb`, position: [-2.8, 0, -3.7], scale: 1.7 },
  { asset: `${ROOT}/environment-oven.glb`, position: [-6.7, 0, -3.8], scale: 1.6 },
  { asset: `${ROOT}/environment-fridge.glb`, position: [-6.7, 0, -1.8], rotation: [0, 90, 0], scale: 1.6 },
  { asset: `${ROOT}/environment-arch.glb`, position: [0, 0, -5.8], scale: 2 },
  { asset: `${ROOT}/environment-sofa.glb`, position: [5.5, 0, -3.8], rotation: [0, 180, 0], scale: 1.6 },
  { asset: `${ROOT}/environment-table.glb`, position: [4.8, 0, -1.2], scale: 1.6 },
  { asset: `${ROOT}/environment-chair1.glb`, position: [3.8, 0, -1.2], rotation: [0, 90, 0], scale: 1.6 },
  { asset: `${ROOT}/environment-chair1.glb`, position: [5.8, 0, -1.2], rotation: [0, -90, 0], scale: 1.6 },
  { asset: `${ROOT}/environment-table.glb`, position: [4.8, 0, 2.2], scale: 1.6 },
  { asset: `${ROOT}/environment-stool.glb`, position: [3.8, 0, 2.2], rotation: [0, 90, 0], scale: 1.6 },
  { asset: `${ROOT}/environment-stool.glb`, position: [5.8, 0, 2.2], rotation: [0, -90, 0], scale: 1.6 },
  { asset: `${ROOT}/decoration-plant1.glb`, position: [7, 0, -4.7], scale: 1.7 },
  { asset: `${ROOT}/decoration-plant1.glb`, position: [-6.8, 0, 4.8], scale: 1.5 },
  { asset: `${ROOT}/decoration-light.glb`, position: [0, 3.8, 0], scale: 1.5 },
  { asset: `${ROOT}/decoration-light.glb`, position: [4.8, 3.8, 0], scale: 1.5 },
  { asset: `${ROOT}/environment-woodenbeam.glb`, position: [0, 3.8, -2.8], rotation: [0, 90, 0], scale: 2 },
];

export const restaurantWalkBounds = { minX: -6.8, maxX: 6.8, minZ: -4.6, maxZ: 4.8 } as const;
export const restaurantPlayerSpawn: [number, number, number] = [0, 0, 4];
export const restaurantMarinaSpawn: [number, number, number] = [1.25, 0, 0.45];
