import { AdminSellerDetailView } from "@/components/yatta/views";

export default async function AdminSellerPage({
  params,
}: {
  params: Promise<{ sellerId: string }>;
}) {
  const { sellerId } = await params;
  return <AdminSellerDetailView sellerId={sellerId} />;
}
