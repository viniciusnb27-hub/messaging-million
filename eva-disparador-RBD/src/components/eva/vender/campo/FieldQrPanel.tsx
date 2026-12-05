import { CARD_CLASS, SECONDARY_BTN, SELECTED_CLASS } from "@/components/eva/vender/campo/helpers";
import { cn } from "@/lib/utils";
import { useMemo, useState } from "react";
import { Check, QrCode } from "lucide-react";
import { Button } from "@/components/ui/button";
import { qrSvg } from "@/components/eva/vender/campo/qr";
import { fieldQrLink, inviteText, type FieldSellerCode } from "@/lib/eva/vender/campo-client";
import { VENDER_PRODUCT_LABEL, type VenderProductCode } from "@/lib/eva/vender/contract";

/** QR sempre preto sobre branco, em qualquer tema: leitor de câmera não lê QR invertido. */
export function FieldQrCode({ link, label }: { link: string; label: string }) {
  const svg = useMemo(() => {
    try {
      return qrSvg(link);
    } catch {
      return null;
    }
  }, [link]);
  if (!svg) return null;
  return (
    <svg
      role="img"
      aria-label={label}
      viewBox={`0 0 ${svg.side} ${svg.side}`}
      shapeRendering="crispEdges"
      className="mx-auto aspect-square w-full max-w-64 rounded-[1.35rem]"
    >
      <rect width={svg.side} height={svg.side} fill="white" />
      <path d={svg.path} fill="black" />
    </svg>
  );
}

/**
 * Plano B "Fale com a Eva": o cliente lê o QR e escreve primeiro. Fica recolhido (botão
 * secundário) e abre sozinho em destaque quando `highlight` (a Eva não conseguiu falar com ele).
 */
export function FieldQrPanel({
  products,
  seller,
  highlight = false,
}: {
  products: readonly VenderProductCode[];
  seller: FieldSellerCode | null;
  highlight?: boolean;
}) {
  const [product, setProduct] = useState<VenderProductCode | null>(null);
  const [shown, setShown] = useState(false);
  const [copied, setCopied] = useState<"ok" | "erro" | null>(null);
  const current = product ?? products[0] ?? null;
  const link = current ? fieldQrLink(current, seller) : null;
  const open = highlight || shown;

  async function copyInvite() {
    if (!link) return;
    try {
      await navigator.clipboard.writeText(inviteText(link));
      setCopied("ok");
    } catch {
      setCopied("erro");
    }
  }

  return (
    <section
      aria-labelledby="campo-qr"
      className={cn("space-y-3", CARD_CLASS, highlight && "border-2 border-eva-v-action")}
    >
      <h2 id="campo-qr" className="flex items-center gap-2 text-base font-semibold text-foreground">
        <QrCode className="size-5 text-eva-v-action" aria-hidden="true" />
        {highlight ? "Plano B: QR “Fale com a Eva”" : "QR “Fale com a Eva”"}
      </h2>
      {highlight ? (
        <p className="text-sm text-foreground">
          A Eva ainda não conseguiu falar com o cliente. Peça para ele ler o QR e mandar a mensagem.
        </p>
      ) : null}
      {!open ? (
        <Button
          variant="outline"
          className={cn(SECONDARY_BTN, "w-full")}
          onClick={() => setShown(true)}
        >
          Mostrar QR
        </Button>
      ) : (
        <>
          {products.length > 1 ? (
            <div role="group" aria-label="Produto do QR" className="flex flex-wrap gap-2">
              {products.map((code) => (
                <Button
                  key={code}
                  type="button"
                  size="sm"
                  className={cn(SECONDARY_BTN, code === current && SELECTED_CLASS)}
                  variant="outline"
                  aria-pressed={code === current}
                  onClick={() => setProduct(code)}
                >
                  {code === current ? <Check className="mr-1 size-4" aria-hidden="true" /> : null}
                  {VENDER_PRODUCT_LABEL[code]}
                </Button>
              ))}
            </div>
          ) : null}
          {link && current ? (
            <>
              <FieldQrCode
                link={link}
                label={`QR para o cliente falar com a Eva sobre ${VENDER_PRODUCT_LABEL[current]}`}
              />
              <p className="text-center text-sm text-muted-foreground">
                O cliente lê com a câmera e manda a mensagem para a Eva.
              </p>
              <Button
                variant="outline"
                className="min-h-11 w-full"
                onClick={() => void copyInvite()}
              >
                Copiar convite
              </Button>
              {copied ? (
                <p
                  role={copied === "ok" ? "status" : "alert"}
                  className="text-center text-sm text-muted-foreground"
                >
                  {copied === "ok"
                    ? "Convite copiado. Mande por qualquer canal."
                    : "Não foi possível copiar. Mostre o QR ao cliente."}
                </p>
              ) : null}
            </>
          ) : (
            <p className="text-sm text-muted-foreground">
              O QR deste produto ainda não está disponível: falta o seu código de vendedor ou o
              número do WhatsApp comercial.
            </p>
          )}
        </>
      )}
    </section>
  );
}
