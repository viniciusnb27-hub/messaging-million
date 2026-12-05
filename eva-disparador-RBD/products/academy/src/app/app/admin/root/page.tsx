import { RootAdminView } from "@/components/yatta/views";
import { requireAcademyRootAdmin } from "@/lib/auth/central-auth";

export default async function RootAdminPage() {
  await requireAcademyRootAdmin();
  return <RootAdminView />;
}
