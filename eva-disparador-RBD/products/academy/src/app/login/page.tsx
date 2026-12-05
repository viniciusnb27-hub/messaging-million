import { evaLoginUrl } from "@/lib/auth/public-url";

export default function LoginPage() {
  return (
    <main className="flex min-h-screen items-center justify-center px-4 py-8">
      <div className="w-full max-w-md rounded-3xl border border-white/10 bg-white/[0.04] p-6 text-center">
        <div className="gold-gradient mx-auto flex size-12 items-center justify-center rounded-[18px] text-xl font-black text-white">Y</div>
        <h1 className="mt-6 text-2xl font-semibold text-white">Entre pela EVA</h1>
        <p className="mt-2 text-sm text-slate-400">
          O Academy usa o mesmo login da EVA. Abra a EVA e clique em &ldquo;Entrar no Academy&rdquo;.
        </p>
        <a
          href={evaLoginUrl}
          className="mt-6 inline-flex h-11 w-full items-center justify-center rounded-2xl bg-[#00A5BD] text-sm font-semibold text-white hover:opacity-90"
        >
          Ir para a EVA
        </a>
      </div>
    </main>
  );
}
