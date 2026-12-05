/**
 * Placeholder intentionally small.
 * Run `pnpm db:types` after applying migrations to replace this file.
 * O Gestor usa o schema `gestor` do projeto Supabase do EVA.
 */
export type Json =
  | string
  | number
  | boolean
  | null
  | { [key: string]: Json | undefined }
  | Json[];

interface PlaceholderSchema {
  Tables: Record<string, never>;
  Views: Record<string, never>;
  Functions: Record<string, never>;
  Enums: Record<string, never>;
  CompositeTypes: Record<string, never>;
}

export interface Database {
  public: PlaceholderSchema;
  gestor: PlaceholderSchema;
}
