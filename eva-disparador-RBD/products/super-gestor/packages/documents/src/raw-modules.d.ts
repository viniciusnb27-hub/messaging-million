// Tipos dos imports `?raw` (texto do arquivo) usados por
// `vehicle-contract-templates.ts`, sem depender de `vite/client`.
declare module "*?raw" {
  const content: string;
  export default content;
}
