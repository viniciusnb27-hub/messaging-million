import { requireAcademyAdmin } from "@/lib/auth/central-auth";

export default async function AdminLayout({ children }: { children: React.ReactNode }) {
  await requireAcademyAdmin();
  return children;
}

