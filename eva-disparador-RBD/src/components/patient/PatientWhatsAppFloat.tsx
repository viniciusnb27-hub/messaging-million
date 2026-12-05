import { useLocation } from "react-router-dom";
import { patientWhatsAppFloatUrl } from "@/lib/mobimedical-contact";

/**
 * Floating WhatsApp button on every page of the patient host (owner request, 30/10):
 * login, sign-up, legal pages and the portal. A plain customer-initiated link; it sends
 * nothing by itself.
 */
export function PatientWhatsAppFloat() {
  const { pathname } = useLocation();
  return (
    <a
      href={patientWhatsAppFloatUrl(pathname)}
      target="_blank"
      rel="noopener noreferrer"
      aria-label="Falar com a MobiMedical no WhatsApp (abre em nova aba)"
      className="fixed right-4 z-40 grid h-14 w-14 place-items-center rounded-full bg-whatsapp text-whatsapp-foreground shadow-lg transition-transform hover:scale-105 focus-visible:outline focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring sm:right-6"
      style={{ bottom: "max(16px, env(safe-area-inset-bottom))" }}
    >
      <svg viewBox="0 0 32 32" width="30" height="30" aria-hidden="true" fill="currentColor">
        <path d="M16.03 3C8.85 3 3.03 8.82 3.03 16c0 2.3.6 4.53 1.75 6.5L3 29l6.68-1.75A12.95 12.95 0 0 0 16.03 29C23.2 29 29 23.18 29 16S23.2 3 16.03 3Zm0 23.62c-2 0-3.96-.54-5.67-1.56l-.4-.24-3.97 1.04 1.06-3.86-.26-.4A10.6 10.6 0 0 1 5.4 16c0-5.86 4.77-10.62 10.63-10.62 5.85 0 10.6 4.76 10.6 10.62 0 5.86-4.75 10.62-10.6 10.62Zm5.82-7.95c-.32-.16-1.89-.93-2.18-1.04-.3-.1-.5-.16-.72.16-.21.32-.83 1.04-1.01 1.25-.19.21-.37.24-.69.08-.32-.16-1.35-.5-2.57-1.59-.95-.85-1.6-1.9-1.78-2.22-.19-.32-.02-.49.14-.65.14-.14.32-.37.48-.56.16-.19.21-.32.32-.53.1-.21.05-.4-.03-.56-.08-.16-.72-1.73-.98-2.37-.26-.62-.52-.54-.72-.55h-.61c-.21 0-.56.08-.85.4-.3.32-1.12 1.09-1.12 2.66s1.15 3.09 1.31 3.3c.16.21 2.26 3.45 5.47 4.84.76.33 1.36.53 1.83.68.77.24 1.47.21 2.02.13.62-.09 1.89-.77 2.16-1.52.26-.74.26-1.38.18-1.52-.08-.13-.29-.21-.61-.37Z" />
      </svg>
    </a>
  );
}
