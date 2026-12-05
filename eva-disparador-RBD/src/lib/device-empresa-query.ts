import type { SupabaseClient } from "@supabase/supabase-js";
import { supabase } from "@/integrations/supabase/client";
import type { Database } from "@/integrations/supabase/types";

type DeviceEmpresaAssignment = {
  device_id: string;
  empresa_id: string;
  product_key: string | null;
  released_at: string | null;
};

type DatabaseWithDeviceEmpresaAssignments = Omit<Database, "public"> & {
  public: Omit<Database["public"], "Tables"> & {
    Tables: Database["public"]["Tables"] & {
      device_empresa_assignments: {
        Row: DeviceEmpresaAssignment;
        Insert: DeviceEmpresaAssignment;
        Update: Partial<DeviceEmpresaAssignment>;
        Relationships: [];
      };
    };
  };
};

// The assignment table remains protected by database RLS. This bridge only fills
// the checked-in generated types until the schema reconciliation lane refreshes them.
export const deviceEmpresaQuery =
  supabase as unknown as SupabaseClient<DatabaseWithDeviceEmpresaAssignments>;
